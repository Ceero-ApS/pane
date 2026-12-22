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
import socket
import sys

import contextlib
import json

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
from pymobiledevice3.remote.core_device.screen_stream import ScreenStreamServer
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


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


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


async def pick_tunnel(udid: str | None, transport: str) -> tuple[UserspaceRsdTunnel, str]:
    """USB when the cable is in, else Wi-Fi (RemotePairing over bonjour). ``transport`` forces one.

    Wi-Fi needs a RemotePairing record, made once over a trusted link with
    ``pymobiledevice3 lockdown remotepairing --pair`` (promptless, no dialog on the phone).
    """
    if transport == "auto":
        try:
            usb = [d for d in await list_devices() if d.is_usb and udid in (None, d.serial)]
        except Exception:  # usbmuxd unreachable: let the Wi-Fi path try
            usb = []
        transport = "usb" if usb else "wifi"
    if transport == "usb":
        state("connecting", "usb")
        return UserspaceRsdTunnel(serial=udid), "usb"
    if multicast_blocked():
        state("local-network-blocked")
        raise RuntimeError("Local Network access not granted to this app yet")
    state("connecting", "wifi")
    return UserspaceRsdTunnel(serial=udid, remotepairing=True), "wifi"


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


async def run(port: int, udid: str | None, retry_seconds: float, transport: str = "auto",
              motion_idr: bool = False) -> None:
    port = port or free_port()  # 0 = pick a free one (a fixed port may belong to another app)
    watcher = asyncio.create_task(_exit_with_parent())  # noqa: F841 (kept alive for the process lifetime)
    first = True
    while True:
        try:
            state("looking")
            tunnel, used = await pick_tunnel(udid, transport)
            async with tunnel as rsd:
                log.info("tunnel up over %s", used)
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
                print(f"MIRROR_URL=http://127.0.0.1:{port}/", flush=True)  # parsed by the native window
                state("streaming")
                await server.serve()
        except asyncio.CancelledError:
            raise
        except Exception as e:  # device unplugged, locked at boot, tunnel dropped...
            log.warning("mirror session ended: %r; retrying in %.0fs", e, retry_seconds)
            if "DeviceNotFound" in type(e).__name__ or "did not answer" in str(e):
                state("no-device")
        # Retry fast the first time (the Local Network grant usually lands within a second), then back off.
        await asyncio.sleep(0.7 if first else retry_seconds)
        first = False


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
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
