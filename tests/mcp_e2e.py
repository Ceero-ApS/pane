"""End-to-end over real MCP stdio: list tools, Spotlight type test. Needs iPhone on USB, unlocked."""
import asyncio, base64, sys
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

OUT = sys.argv[1]

async def main():
    params = StdioServerParameters(command=sys.executable, args=["-m", "iphone_mcp.server"])
    async with stdio_client(params) as (r, w):
        async with ClientSession(r, w) as s:
            await s.initialize()
            tools = await s.list_tools()
            print("tools:", [t.name for t in tools.tools])
            async def call(tool, **kw):
                res = await s.call_tool(tool, kw)
                for c in res.content:
                    if c.type == "image":
                        open(f"{OUT}/e2e.png", "wb").write(base64.b64decode(c.data)); print(tool, "-> image", len(c.data))
                    else:
                        print(tool, "->", c.text[:80])
                return res
            await call("press_button", name="home")
            await asyncio.sleep(0.8)
            await call("swipe", x1=330, y1=500, x2=330, y2=1000)   # pull down: Spotlight
            await asyncio.sleep(1.0)
            await call("type_text", text="Calc")
            await asyncio.sleep(0.8)
            res = await s.call_tool("screenshot", {})
            for c in res.content:
                if c.type == "image": open(f"{OUT}/spotlight.png", "wb").write(base64.b64decode(c.data)); print("spotlight shot saved")
            await call("press_button", name="home")
asyncio.run(main())
