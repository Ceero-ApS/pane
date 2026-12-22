"""Direct engine smoke test + latency numbers. Needs the iPhone on USB, unlocked."""
import asyncio, time, sys
from iphone_mcp.engine import Device

async def timed(label, coro):
    t = time.perf_counter(); r = await coro
    print(f"{label:<28}{(time.perf_counter()-t)*1000:8.0f} ms", flush=True); return r

async def main():
    d = Device()
    try:
        png, size, native = await timed("screenshot (cold, +tunnel)", d.screenshot())
        print("   shot", size, "native", native, len(png), "bytes")
        for i in range(3):
            await timed(f"screenshot (warm {i+1})", d.screenshot())
        await timed("button home", d.press_button("home"))
        await timed("swipe left (page)", d.swipe(560, 700, 100, 700))
        await asyncio.sleep(0.8)
        await timed("swipe right (back)", d.swipe(100, 700, 560, 700))
        await timed("tap empty gap", d.tap(330, 440))
        apps = await timed("list_apps", d.list_apps())
        print("   apps:", len(apps), apps[:2])
        await timed("launch Settings", d.launch_app("com.apple.Preferences"))
        await asyncio.sleep(1.5)
        png, *_ = await d.screenshot(); open(sys.argv[1] + "/settings.png", "wb").write(png)
        await timed("button home", d.press_button("home"))
    finally:
        await d.close()
asyncio.run(main())
