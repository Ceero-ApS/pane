"""Persistent iPhone session: one userspace tunnel, long-lived CoreDevice services.

The pymobiledevice3 CLI pays ~4 s per call to set up the tunnel. Here the tunnel and the
screen-capture / HID / app services are opened once and reused; on any failure the whole
session is rebuilt and the call retried once.
"""

from __future__ import annotations

import asyncio
import io
import logging
import os
from contextlib import AsyncExitStack
from typing import Any, Awaitable, Callable, Optional, TypeVar

from PIL import Image
from pymobiledevice3.remote.core_device.app_service import AppServiceService
from pymobiledevice3.remote.core_device.hid_service import (
    ASCII_TO_HID,
    DIGITIZER_EDGE_NONE,
    DIGITIZER_TARGET_MAIN_SCREEN,
    HID_BUTTON_STATE_DOWN,
    HID_BUTTON_STATE_UP,
    KEY_LEFT_SHIFT,
    IndigoHIDService,
    touch_session,
)
from pymobiledevice3.remote.core_device.screen_capture_service import ScreenCaptureService
from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel

from .mirror import usb_iphone

log = logging.getLogger("iphone_mcp.engine")
T = TypeVar("T")

# Image width handed to the model. Tool coordinates are pixels of THIS image.
SHOT_WIDTH = int(os.environ.get("IPHONE_MCP_SHOT_WIDTH", "660"))

# name -> (usage page, usage code, hold seconds); mirrors pymobiledevice3's ButtonName table.
BUTTONS: dict[str, tuple[int, int, float]] = {
    "volume-up": (0x0C, 0xE9, 0.05),
    "volume-down": (0x0C, 0xEA, 0.05),
    "mute": (0x0C, 0xE2, 0.05),
    "siri": (0x0C, 0xCF, 1.0),
}


def _button_table() -> dict[str, tuple[int, int, float]]:
    """Take home/lock from pymobiledevice3 itself so the usage codes can't drift from the library."""
    from pymobiledevice3.cli.developer.core_device import ButtonName

    table = dict(BUTTONS)
    for name in ("home", "lock"):
        table[name] = ButtonName(name).usage()
    return table


class Device:
    def __init__(self, udid: Optional[str] = None) -> None:
        self.udid = udid or os.environ.get("IPHONE_MCP_UDID")
        self._lock = asyncio.Lock()
        self._stack: Optional[AsyncExitStack] = None
        self._rsd: Any = None
        self._capture: Optional[ScreenCaptureService] = None
        self._hid: Optional[IndigoHIDService] = None
        self._apps: Optional[AppServiceService] = None
        self._display_id: Optional[str] = None
        self._buttons = _button_table()
        # size of the (downscaled) image last returned by screenshot()
        self.shot_size: Optional[tuple[int, int]] = None

    # -- session lifecycle -------------------------------------------------
    async def _open(self) -> None:
        stack = AsyncExitStack()
        try:
            serial = await usb_iphone(self.udid)  # never an iPad; no iPhone on the cable means Wi-Fi
            self._rsd = await stack.enter_async_context(
                UserspaceRsdTunnel(serial=serial or self.udid, remotepairing=serial is None))
            self._capture = await stack.enter_async_context(ScreenCaptureService(self._rsd))
            self._hid = await stack.enter_async_context(IndigoHIDService(self._rsd))
            self._apps = await stack.enter_async_context(AppServiceService(self._rsd))
            self._display_id = await self._capture.active_display_unique_id()
        except BaseException:
            await stack.aclose()
            raise
        self._stack = stack
        log.info("iPhone session open")

    async def _close(self) -> None:
        stack, self._stack = self._stack, None
        self._rsd = self._capture = self._hid = self._apps = None
        if stack is not None:
            try:
                await asyncio.wait_for(stack.aclose(), timeout=10)
            except Exception as e:  # a dead session may refuse to close cleanly
                log.warning("error closing session: %r", e)

    async def close(self) -> None:
        async with self._lock:
            await self._close()

    async def _run(self, fn: Callable[[], Awaitable[T]]) -> T:
        async with self._lock:
            for attempt in (1, 2):
                try:
                    if self._stack is None:
                        await self._open()
                    return await fn()
                except Exception as e:
                    log.warning("call failed (attempt %d): %r", attempt, e)
                    await self._close()
                    if attempt == 2:
                        raise
            raise AssertionError("unreachable")

    # -- screen ------------------------------------------------------------
    async def screenshot(self) -> tuple[bytes, tuple[int, int], tuple[int, int]]:
        """PNG bytes of the downscaled image, its (w, h), and the native (w, h)."""

        async def go() -> bytes:
            assert self._capture is not None
            resp = await self._capture.capture_screenshot(display_unique_id=self._display_id)
            return resp["image"]

        raw = await self._run(go)
        img = Image.open(io.BytesIO(raw))
        native = img.size
        h = round(native[1] * SHOT_WIDTH / native[0])
        small = img.convert("RGB").resize((SHOT_WIDTH, h), Image.LANCZOS)
        out = io.BytesIO()
        small.save(out, format="PNG", optimize=False)
        self.shot_size = small.size
        return out.getvalue(), small.size, native

    async def _ensure_size(self) -> tuple[int, int]:
        if self.shot_size is None:
            await self.screenshot()
        assert self.shot_size is not None
        return self.shot_size

    def _frac(self, x: float, y: float, size: tuple[int, int]) -> tuple[float, float]:
        w, h = size
        return min(max(x / w, 0.0), 1.0), min(max(y / h, 0.0), 1.0)

    # -- input -------------------------------------------------------------
    async def tap(self, x: float, y: float, hold: float = 0.05) -> None:
        fx, fy = self._frac(x, y, await self._ensure_size())

        async def go() -> None:
            assert self._hid is not None
            await self._hid.tap(fx, fy, hold, DIGITIZER_TARGET_MAIN_SCREEN)

        await self._run(go)

    async def swipe(self, x1: float, y1: float, x2: float, y2: float, duration: float = 0.3) -> None:
        size = await self._ensure_size()
        f1, f2 = self._frac(x1, y1, size), self._frac(x2, y2, size)

        async def go() -> None:
            assert self._hid is not None
            await self._hid.drag(
                f1[0], f1[1], f2[0], f2[1], 20, duration, DIGITIZER_EDGE_NONE, None, DIGITIZER_TARGET_MAIN_SCREEN
            )

        await self._run(go)

    async def press_button(self, name: str) -> None:
        if name not in self._buttons:
            raise ValueError(f"unknown button {name!r}; choose from {sorted(self._buttons)}")
        page, code, hold = self._buttons[name]

        async def go() -> None:
            assert self._hid is not None
            await self._hid.send_button(page, code, HID_BUTTON_STATE_DOWN)
            await asyncio.sleep(hold)
            await self._hid.send_button(page, code, HID_BUTTON_STATE_UP)

        await self._run(go)

    async def type_text(self, text: str, char_delay: float = 0.04, inter_delay: float = 0.02) -> None:
        bad = [c for c in text if c not in ASCII_TO_HID]
        if bad:
            raise ValueError(f"unsupported characters (printable ASCII, \\n and \\t only): {sorted(set(bad))!r}")

        async def go() -> None:
            async with touch_session(self._rsd) as svc:
                kb = await svc.create_keyboard_service()
                for ch in text:
                    usage, needs_shift = ASCII_TO_HID[ch]
                    if needs_shift:
                        await svc.send_keyboard(kb, (KEY_LEFT_SHIFT,))
                        await asyncio.sleep(char_delay)
                    await svc.send_keyboard(kb, (KEY_LEFT_SHIFT, usage) if needs_shift else (usage,))
                    await asyncio.sleep(char_delay)
                    await svc.send_keyboard(kb, ())
                    await asyncio.sleep(inter_delay)

        await self._run(go)

    # -- apps --------------------------------------------------------------
    async def launch_app(self, bundle_id: str) -> None:
        async def go() -> None:
            assert self._apps is not None
            await self._apps.launch_application(bundle_id, kill_existing=False)

        await self._run(go)

    async def list_apps(self) -> list[dict[str, Any]]:
        async def go() -> list[dict[str, Any]]:
            assert self._apps is not None
            return await self._apps.list_apps(
                include_app_clips=False,
                include_hidden_apps=False,
                include_internal_apps=False,
                include_default_apps=True,
                include_removable_apps=True,
            )

        return await self._run(go)
