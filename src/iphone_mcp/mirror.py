"""Live mirror server: pymobiledevice3's ScreenStreamServer on loopback over a userspace tunnel.

Serves a browser viewer (HEVC via WebCodecs) with touch, buttons, keyboard, clipboard, audio and
recording. The native window in `mirror-app/` just hosts this page. Binds 127.0.0.1 only: anyone on
this Mac who can reach the port can drive the phone, so never pass a non-loopback bind.

    python -m iphone_mcp.mirror [--port N (default: a free port)] [--udid UDID] [--transport auto|usb|wifi] [--motion-idr]
"""

from __future__ import annotations

import argparse
import asyncio
import logging
import os
import signal
import socket
import sys

import contextlib
import json
import hmac
import plistlib
import secrets

from pymobiledevice3.exceptions import RemotePairingCompletedError
from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.remote.core_device.hid_service import (
    DIGITIZER_EDGE_BOTTOM,
    DIGITIZER_EDGE_LEFT,
    DIGITIZER_EDGE_RIGHT,
    DIGITIZER_EDGE_TOP,
    DIGITIZER_EVENT_END,
    DIGITIZER_EVENT_POSITION,
    DIGITIZER_EVENT_START,
    IndigoHIDService,
)
from pymobiledevice3.remote.core_device.app_service import AppServiceService
from pymobiledevice3.remote.core_device.screen_stream import ScreenStreamServer
from pymobiledevice3.remote.tunnel_service import RemotePairingLockdownService
from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel
from pymobiledevice3.usbmux import list_devices

log = logging.getLogger("iphone_mcp.mirror")


EDGES = {"top": DIGITIZER_EDGE_TOP, "bottom": DIGITIZER_EDGE_BOTTOM,
         "left": DIGITIZER_EDGE_LEFT, "right": DIGITIZER_EDGE_RIGHT}


class MirrorServer(ScreenStreamServer):
    """ScreenStreamServer plus system edge gestures (notifications, control center, app switcher).

    The stock /touch path cannot flag a touch as starting at a screen edge, so iOS ignores swipes that
    begin at the very top/bottom. A /touch body with ``"edge": "top|bottom|left|right"`` goes through
    the Indigo HID service instead, which can.
    """

    def _refuse_request(self, headers):
        if not loopback_host(headers.get("host", "")):
            return b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        return super()._refuse_request(headers)

    _indigo: IndigoHIDService | None = None
    _indigo_stack: contextlib.AsyncExitStack | None = None
    _edge_down = False

    async def _ensure_indigo(self) -> IndigoHIDService:
        if self._indigo is None:
            self._indigo_stack = contextlib.AsyncExitStack()
            self._indigo = await self._indigo_stack.enter_async_context(IndigoHIDService(self._rsd))
        return self._indigo

    async def _handle_touch(self, body: bytes) -> tuple[int, bytes]:
        try:
            data = json.loads(body)
        except json.JSONDecodeError:
            return await super()._handle_touch(body)
        edge = EDGES.get(str(data.get("edge", "")))
        if edge is None:
            return await super()._handle_touch(body)
        try:
            hid = await self._ensure_indigo()
            x, y = int(data["x"]) / 65535, int(data["y"]) / 65535
            op = data["type"]
            if op == "contact":
                ev = DIGITIZER_EVENT_POSITION if self._edge_down else DIGITIZER_EVENT_START
                self._edge_down = True
            elif op == "release":
                ev, self._edge_down = DIGITIZER_EVENT_END, False
            else:
                return 400, b"edge touches take contact/release"
            await hid.send_digitizer(x, y, ev, edge=edge)
        except Exception as e:
            self._indigo = None  # reopen next time
            return 500, f"edge touch failed: {e!r}".encode()
        return 200, b"ok"


_LOOPBACK_HOSTS = {"127.0.0.1", "localhost", "[::1]"}


def loopback_host(host_header: str) -> bool:
    """True when a Host header names this machine. A DNS-rebinding page reaches 127.0.0.1 under its own
    name (the browser then sends Origin == Host, so an origin check alone passes), so the name must be checked."""
    h = host_header.strip().lower()
    name = h.split("]")[0] + "]" if h.startswith("[") else h.rsplit(":", 1)[0] if ":" in h else h
    return name in _LOOPBACK_HOSTS


# System placeholders the phone reports as apps but nobody launches (verified against iOS 27.2).
_HIDDEN_APPS = {"com.apple.ActivityMessagesApp", "com.apple.icloud.apps.messages.business"}


def user_facing(app: dict) -> bool:
    """False for daemons and wrappers (/System/Library/...), hidden/internal flags and known placeholders."""
    bid = app.get("bundleIdentifier") or app.get("bundleID")
    return bool(bid) and bid not in _HIDDEN_APPS and not str(app.get("path", "")).startswith("/System/") \
        and not app.get("isHidden") and not app.get("isInternal")


class PaneApi:
    """Tiny loopback API beside the viewer: GET /apps and POST /launch for the app launcher.

    The viewer server has no such routes, so this one lives on its own port. Every request needs the per-session
    token (handed to the window over stdout, never written to disk) and, when a browser sends an Origin, it has to
    be the viewer's own origin, so a web page in a real browser cannot drive the phone through it.
    """

    def __init__(self, rsd, viewer_origin: str):
        self._rsd, self._origin = rsd, viewer_origin
        self.token = secrets.token_urlsafe(24)
        self._srv: asyncio.AbstractServer | None = None
        self._apps: AppServiceService | None = None
        self._stack = contextlib.AsyncExitStack()
        self.port = 0

    async def start(self) -> int:
        self._srv = await asyncio.start_server(self._conn, "127.0.0.1", 0)
        self.port = self._srv.sockets[0].getsockname()[1]
        return self.port

    async def close(self) -> None:
        if self._srv:
            self._srv.close()
        with contextlib.suppress(Exception):
            await self._stack.aclose()

    async def _svc(self) -> AppServiceService:
        if self._apps is None:
            self._apps = await self._stack.enter_async_context(AppServiceService(self._rsd))
        return self._apps

    async def _conn(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 5)
            lines = head.decode("latin1").split("\r\n")
            method, path, _ = lines[0].split(" ", 2)
            h = {k.strip().lower(): v.strip() for k, v in (l.split(":", 1) for l in lines[1:] if ":" in l)}
            body = await reader.readexactly(int(h.get("content-length", 0))) if h.get("content-length") else b""
            origin = h.get("origin")
            cors = (f"Access-Control-Allow-Origin: {origin}\r\nAccess-Control-Allow-Headers: x-pane-token, content-type\r\n"
                    "Vary: Origin\r\n") if origin == self._origin else ""
            if method == "OPTIONS":
                code, out = "204 No Content", b""
            elif (not loopback_host(h.get("host", "")) or (origin and origin != self._origin)
                  or not hmac.compare_digest(h.get("x-pane-token", "").encode(), self.token.encode())):
                code, out = "403 Forbidden", b"forbidden"
            elif method == "GET" and path == "/apps":
                apps = await (await self._svc()).list_apps(
                    include_app_clips=False, include_hidden_apps=False, include_internal_apps=False,
                    include_default_apps=True, include_removable_apps=True)
                rows = sorted(({"name": a.get("name") or a.get("displayName") or a.get("bundleIdentifier"),
                                "bundle_id": a.get("bundleIdentifier") or a.get("bundleID")}
                               for a in apps if user_facing(a)), key=lambda d: str(d["name"]).lower())
                code, out = "200 OK", json.dumps(rows).encode()
            elif method == "POST" and path == "/launch":
                bid = str(json.loads(body or b"{}").get("bundle_id", ""))
                if not bid:
                    code, out = "400 Bad Request", b"bundle_id required"
                else:
                    await (await self._svc()).launch_application(bid, kill_existing=False)
                    code, out = "200 OK", b"ok"
            else:
                code, out = "404 Not Found", b"not found"
            writer.write((f"HTTP/1.1 {code}\r\n{cors}Content-Type: application/json\r\nContent-Length: {len(out)}\r\n"
                          "Connection: close\r\n\r\n").encode() + out)
            await writer.drain()
        except Exception as e:  # a bad client or a device hiccup must never take the mirror down
            log.warning("pane api: %r", e)
            self._apps = None
            with contextlib.suppress(Exception):
                writer.write(b"HTTP/1.1 500 Internal Server Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        finally:
            writer.close()


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


_MAX_RETRY_SECONDS = 15.0


def retry_delay(misses: int, base: float) -> float:
    """Seconds to wait after ``misses`` failed sessions in a row: 0.7 first (the Local Network grant usually
    lands within a second), then doubling, so an absent phone does not keep discovery running all day."""
    if misses <= 1:
        return 0.7
    return min(base * 2 ** min(misses - 2, 8), max(base, _MAX_RETRY_SECONDS))


def state(name: str, detail: str = "") -> None:
    """Machine-readable progress for the native window's splash (one ``MIRROR_STATE=`` line per change)."""
    print(f"MIRROR_STATE={name}" + (f" {detail}" if detail else ""), flush=True)


def multicast_blocked() -> bool:
    """True when macOS refuses mDNS from this process (Local Network privacy not granted to the app).

    pymobiledevice3 only finds out after its full ~8 s bonjour timeout; one UDP send tells us in milliseconds.
    """
    import socket
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sk:
            sk.settimeout(0.3)
            sk.sendto(b"", ("224.0.0.251", 5353))
        return False
    except OSError as e:
        return e.errno in (65, 1, 13)  # EHOSTUNREACH / EPERM / EACCES


async def usb_iphone(udid: str | None) -> str | None:
    """Serial of the iPhone on the cable (``udid`` if given), or None. An iPad on USB is not ours to use."""
    try:
        devices = [d for d in await list_devices() if d.is_usb]
    except Exception:  # usbmuxd unreachable: let the Wi-Fi path try
        return None
    for d in devices:
        if udid is not None:
            if d.matches_udid(udid):
                return d.serial
            continue
        try:
            async with asyncio.timeout(5):
                lockdown = await create_using_usbmux(serial=d.serial, autopair=False)
                try:
                    if (lockdown.product_type or "").startswith("iPhone"):
                        return d.serial
                finally:
                    await lockdown.close()
        except Exception as e:
            log.warning("could not identify a USB device, skipping it: %r", e)
    return None


async def refresh_wifi_pairing(serial: str) -> None:
    """While the iPhone is on the cable, make sure it will accept us over Wi-Fi later (no dialog on the phone).

    pymobiledevice3 identifies this Mac by a hash of its hostname, which macOS changes with the network, and the
    phone then rejects the pairing. Storing the identity in the record (``host_identifier``) keeps it fixed.
    """
    try:
        async with asyncio.timeout(10):
            lockdown = await create_using_usbmux(serial=serial, autopair=False)
            try:
                service = await RemotePairingLockdownService.create(lockdown)
                try:
                    with contextlib.suppress(RemotePairingCompletedError):  # raised after a new pairing is saved
                        await service.connect(autopair=True)
                    record = service.pair_record
                    if record is not None and record.get("host_identifier") != service.identifier:
                        record["host_identifier"] = service.identifier
                        service.pair_record_path.write_bytes(plistlib.dumps(record))
                        log.info("Wi-Fi pairing saved")
                finally:
                    await service.close()
            finally:
                await lockdown.close()
    except Exception as e:  # never in the way of mirroring
        log.warning("could not refresh the Wi-Fi pairing: %r", e)


async def pick_tunnel(udid: str | None, transport: str) -> tuple[UserspaceRsdTunnel, str]:
    """USB when an iPhone is on the cable, else Wi-Fi (RemotePairing over bonjour). ``transport`` forces one.

    Wi-Fi needs a RemotePairing record; ``refresh_wifi_pairing`` makes it whenever the iPhone is plugged in.
    """
    serial = await usb_iphone(udid)
    if serial is not None:
        await refresh_wifi_pairing(serial)
    if transport == "usb" and serial is None:
        state("no-device")
        raise RuntimeError("no iPhone on USB")
    if transport != "wifi" and serial is not None:
        state("connecting", "usb")
        return UserspaceRsdTunnel(serial=serial), "usb"
    if multicast_blocked():
        state("local-network-blocked")
        raise RuntimeError("Local Network access not granted to this app yet")
    state("connecting", "wifi")
    return UserspaceRsdTunnel(serial=udid, remotepairing=True), "wifi"


async def _watch_lock(rsd) -> None:
    """Print ``MIRROR_LOCK=1|0`` whenever SpringBoard's lock state changes (the window offers Touch ID unlock on 1).

    The notification proxy only reports a notification's state from iOS 27.2; on older phones this quietly does nothing.
    """
    from pymobiledevice3.services.notification_proxy import RemoteNotificationProxyService
    last = None
    try:
        async with RemoteNotificationProxyService(rsd) as svc:
            while True:
                locked = bool(await svc.notify_get_state("com.apple.springboard.lockstate"))
                if locked != last:
                    last = locked
                    print(f"MIRROR_LOCK={int(locked)}", flush=True)
                await asyncio.sleep(1.0)
    except asyncio.CancelledError:
        raise
    except Exception as e:
        log.info("lock state unavailable: %r", e)


async def _exit_with_parent() -> None:
    """The native app passes its pid; if it dies without a clean quit (kill -9, crash) do not linger as an orphan."""
    import os
    pid = int(os.environ.get("PANE_PARENT_PID", "0") or 0)
    if not pid:
        return
    while True:
        await asyncio.sleep(2)
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            log.info("parent %d is gone, exiting", pid)
            os._exit(0)
        except PermissionError:
            pass


def _stop_on_signals(task: asyncio.Task) -> None:
    """SIGTERM/SIGINT end ``run``. ``serve()`` takes these handlers over while it runs, so call again after it."""
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, task.cancel)


async def run(port: int, udid: str | None, retry_seconds: float, transport: str = "auto",
              motion_idr: bool = False) -> None:
    port = port or free_port()  # 0 = pick a free one (a fixed port may belong to another app)
    watcher = asyncio.create_task(_exit_with_parent())  # noqa: F841 (kept alive for the process lifetime)
    misses = 0
    me = asyncio.current_task()
    _stop_on_signals(me)
    while True:
        try:
            state("looking")
            tunnel, used = await pick_tunnel(udid, transport)
            async with tunnel as rsd:
                log.info("tunnel up over %s", used)
                misses = 0
                server = MirrorServer(
                    rsd,
                    bind="127.0.0.1",
                    http_port=port,
                    audio_default_on=False,  # the viewer's "Enable Sound" button turns it on
                    ltrp_enabled=False,
                    # Off: with it on, the server forces a keyframe every ~1 s whenever the screen
                    # "moves", and an animated Clock icon counts as motion. Each keyframe re-encodes the
                    # whole picture and shows as a once-a-second pulse in text edges and photos.
                    motion_idr=motion_idr,
                    compensate=True,
                )
                log.info("mirror ready on http://127.0.0.1:%d/", port)
                pane_api = PaneApi(rsd, f"http://127.0.0.1:{port}")
                api_port = await pane_api.start()
                print(f"MIRROR_API=http://127.0.0.1:{api_port} {pane_api.token}", flush=True)  # parsed by the native window
                print(f"MIRROR_URL=http://127.0.0.1:{port}/", flush=True)  # parsed by the native window
                state("streaming")
                lock_task = asyncio.create_task(_watch_lock(rsd))
                try:
                    await server.serve()
                    # serve() returns for two reasons: the device went away (reconnect) or we were told to stop.
                    if not server._device_disconnected.is_set():
                        return
                finally:
                    _stop_on_signals(me)
                    lock_task.cancel()
                    await pane_api.close()
        except asyncio.CancelledError:
            raise
        except Exception as e:  # device unplugged, locked at boot, tunnel dropped...
            log.warning("mirror session ended: %r; retrying", e)
            if "DeviceNotFound" in type(e).__name__ or "did not answer" in str(e):
                state("no-device")
        misses += 1
        await asyncio.sleep(retry_delay(misses, retry_seconds))


def main() -> None:
    p = argparse.ArgumentParser(prog="iphone-mirror")
    p.add_argument("--port", type=int, default=int(os.environ.get("IPHONE_MIRROR_PORT", "0")))
    p.add_argument("--udid", default=os.environ.get("IPHONE_MCP_UDID"))
    p.add_argument("--transport", choices=["auto", "usb", "wifi"],
                   default=os.environ.get("IPHONE_MIRROR_TRANSPORT", "auto"))
    p.add_argument("--retry-seconds", type=float, default=2.0)
    p.add_argument("--motion-idr", action="store_true",
                   default=os.environ.get("IPHONE_MIRROR_MOTION_IDR") == "1",
                   help="force a keyframe every second while the screen moves (faster recovery, visible pulsing)")
    args = p.parse_args()
    logging.basicConfig(stream=sys.stderr, level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    try:
        asyncio.run(run(args.port, args.udid, args.retry_seconds, args.transport, args.motion_idr))
    except (KeyboardInterrupt, asyncio.CancelledError):
        pass


if __name__ == "__main__":
    main()
