"""stdio MCP server: Claude sees and drives a real iPhone, over USB or else Wi-Fi.

Coordinates for tap/swipe are pixels of the image returned by `screenshot` (portrait, origin
top-left). Set IPHONE_MCP_READONLY=1 to expose screenshots only, IPHONE_MCP_UDID to pick a device.
"""

from __future__ import annotations

import logging
import os
import sys
from contextlib import asynccontextmanager
from typing import Any, AsyncIterator

from mcp.server.fastmcp import FastMCP, Image

from .engine import Device

logging.basicConfig(stream=sys.stderr, level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
log = logging.getLogger("iphone_mcp")

READONLY = os.environ.get("IPHONE_MCP_READONLY") == "1"
device = Device()


@asynccontextmanager
async def lifespan(_: FastMCP) -> AsyncIterator[None]:
    try:
        yield
    finally:
        await device.close()


mcp = FastMCP("iphone", instructions=(
    "Controls the user's REAL iPhone (not a simulator), the same phone the Pane app mirrors on their Mac. "
    "Use it whenever a task needs a real device: live-testing a deployed or TestFlight app, a PWA or website in "
    "mobile Safari, push notifications, camera/GPS/biometric flows, or anything the iOS Simulator cannot show. "
    "Prefer it over the simulator when the user says 'on my phone', 'real device' or 'live test'. "
    "Workflow: `list_apps` to find the bundle id, `launch_app`, then `screenshot` first and after every action "
    "to see the result. x/y arguments are pixel coordinates in the most recent screenshot image. "
    "For a website, launch com.apple.mobilesafari and open the address bar. "
    "Never type the phone passcode or any password: if the phone is locked, ask the user to unlock it "
    "(Pane's Wake & Unlock lets them type it on their Mac keyboard). The user can watch everything live in Pane."
), lifespan=lifespan)


def _guard() -> None:
    if READONLY:
        raise PermissionError("iphone-mcp is running read-only (IPHONE_MCP_READONLY=1)")


@mcp.tool()
async def screenshot() -> Image:
    """Capture the iPhone screen. Returns a PNG; tap/swipe coordinates are pixels of this image."""
    png, size, native = await device.screenshot()
    log.info("screenshot %sx%s (native %sx%s)", *size, *native)
    return Image(data=png, format="png")


@mcp.tool()
async def tap(x: float, y: float, hold_seconds: float = 0.05) -> str:
    """Tap at (x, y) in screenshot pixels. Use hold_seconds >= 0.6 for a long press."""
    _guard()
    log.info("tap %s,%s hold=%s", x, y, hold_seconds)
    await device.tap(x, y, hold_seconds)
    return "ok"


@mcp.tool()
async def swipe(x1: float, y1: float, x2: float, y2: float, duration_seconds: float = 0.3) -> str:
    """Drag from (x1,y1) to (x2,y2) in screenshot pixels. Swipe up from the bottom edge to go home;
    swipe up in a list to scroll down."""
    _guard()
    log.info("swipe %s,%s -> %s,%s", x1, y1, x2, y2)
    await device.swipe(x1, y1, x2, y2, duration_seconds)
    return "ok"


@mcp.tool()
async def press_button(name: str) -> str:
    """Press a hardware button: home, lock, volume-up, volume-down, mute, siri."""
    _guard()
    log.info("button %s", name)
    await device.press_button(name)
    return "ok"


@mcp.tool()
async def type_text(text: str) -> str:
    """Type text into the focused field using a virtual hardware keyboard (printable ASCII; \\n = Return)."""
    _guard()
    log.info("type_text (%d chars)", len(text))
    await device.type_text(text)
    return "ok"


@mcp.tool()
async def launch_app(bundle_id: str) -> str:
    """Launch (or foreground) an app by bundle id, e.g. com.apple.Preferences. See list_apps."""
    _guard()
    log.info("launch %s", bundle_id)
    await device.launch_app(bundle_id)
    return "ok"


@mcp.tool()
async def list_apps() -> list[dict[str, Any]]:
    """List installed apps as {name, bundle_id}."""
    apps = await device.list_apps()
    out = []
    for a in apps:
        out.append({
            "name": a.get("name") or a.get("displayName") or a.get("bundleIdentifier"),
            "bundle_id": a.get("bundleIdentifier") or a.get("bundleID"),
        })
    return sorted(out, key=lambda d: str(d["name"]).lower())


def main() -> None:
    mcp.run()


if __name__ == "__main__":
    main()
