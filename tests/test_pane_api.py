"""Device-free checks for the token-guarded app launcher API: `.venv/bin/python -m unittest tests.test_pane_api -v`."""
import asyncio, json, unittest

from iphone_mcp.mirror import MirrorServer, PaneApi, loopback_host, user_facing

ORIGIN = "http://127.0.0.1:5555"


class FakeApps:
    def __init__(self): self.launched = []
    async def list_apps(self, **_): return [{"name": "Zed", "bundleIdentifier": "z"}, {"name": "calc", "bundleIdentifier": "c"},
                                            {"name": "AssistiveTouch", "bundleIdentifier": "d", "path": "/System/Library/CoreServices/AssistiveTouch.app"}]
    async def launch_application(self, bid, kill_existing=False): self.launched.append(bid)


async def call(api, method, path, headers=None, body=None):
    r, w = await asyncio.open_connection("127.0.0.1", api.port)
    data = json.dumps(body).encode() if body is not None else b""
    h = {"Host": f"127.0.0.1:{api.port}", "Content-Length": str(len(data)), **(headers or {})}
    w.write((f"{method} {path} HTTP/1.1\r\n" + "".join(f"{k}: {v}\r\n" for k, v in h.items()) + "\r\n").encode() + data)
    await w.drain()
    raw = await r.read(); w.close()
    head, _, out = raw.partition(b"\r\n\r\n")
    return int(head.split()[1]), head.decode().lower(), out


class PaneApiTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.apps = FakeApps(); self.api = PaneApi(None, ORIGIN); self.api._apps = self.apps; await self.api.start()
        self.tok = {"X-Pane-Token": self.api.token}

    async def asyncTearDown(self): await self.api.close()

    async def test_no_token_is_forbidden(self):
        self.assertEqual((await call(self.api, "GET", "/apps"))[0], 403)
        self.assertEqual((await call(self.api, "POST", "/launch", body={"bundle_id": "c"}))[0], 403)
        self.assertEqual(self.apps.launched, [])

    async def test_wrong_token_is_forbidden(self):
        self.assertEqual((await call(self.api, "GET", "/apps", {"X-Pane-Token": "nope"}))[0], 403)

    async def test_foreign_origin_is_forbidden_even_with_token(self):
        code, head, _ = await call(self.api, "POST", "/launch", {**self.tok, "Origin": "https://evil.example"}, {"bundle_id": "c"})
        self.assertEqual(code, 403); self.assertNotIn("access-control-allow-origin", head); self.assertEqual(self.apps.launched, [])

    async def test_apps_sorted_case_insensitive(self):
        code, head, out = await call(self.api, "GET", "/apps", {**self.tok, "Origin": ORIGIN})
        self.assertEqual(code, 200); self.assertIn(f"access-control-allow-origin: {ORIGIN}".lower(), head)
        self.assertEqual([a["name"] for a in json.loads(out)], ["calc", "Zed"])

    async def test_launch_and_validation(self):
        self.assertEqual((await call(self.api, "POST", "/launch", self.tok, {"bundle_id": "c"}))[0], 200)
        self.assertEqual(self.apps.launched, ["c"])
        self.assertEqual((await call(self.api, "POST", "/launch", self.tok, {}))[0], 400)
        self.assertEqual((await call(self.api, "GET", "/nope", self.tok))[0], 404)

    async def test_preflight_needs_no_token(self):
        self.assertEqual((await call(self.api, "OPTIONS", "/launch", {"Origin": ORIGIN}))[0], 204)


class RebindTests(unittest.IsolatedAsyncioTestCase):
    async def test_api_refuses_rebound_host_even_with_token(self):
        api = PaneApi(None, ORIGIN); await api.start()
        try:
            code, _, _ = await call(api, "GET", "/apps", {"X-Pane-Token": api.token, "Host": f"evil.com:{api.port}"})
            self.assertEqual(code, 403)
        finally:
            await api.close()


class HostGuard(unittest.TestCase):
    def test_loopback_host(self):
        for ok in ("127.0.0.1:5000", "localhost:80", "LOCALHOST", "[::1]:9", "127.0.0.1"):
            self.assertTrue(loopback_host(ok), ok)
        for bad in ("evil.com:5000", "127.0.0.1.evil.com", "localhost.evil.com:1", "", "10.0.0.5:80", "[fe80::1]:5"):
            self.assertFalse(loopback_host(bad), bad)

    def test_stream_server_refuses_rebound_host(self):
        srv = object.__new__(MirrorServer); srv._password = None
        self.assertIsNone(srv._refuse_request({"host": "127.0.0.1:5000"}))
        self.assertIn(b"403", srv._refuse_request({"host": "evil.com:5000", "origin": "http://evil.com:5000"}))
        self.assertIn(b"403", srv._refuse_request({"host": "127.0.0.1:5000", "origin": "http://evil.com"}))


class Filter(unittest.TestCase):
    def test_user_facing(self):
        self.assertTrue(user_facing({"bundleIdentifier": "com.apple.Preferences", "path": "/Applications/Preferences.app"}))
        self.assertTrue(user_facing({"bundleIdentifier": "x", "path": "/private/var/containers/Bundle/Application/A/X.app"}))
        self.assertFalse(user_facing({"bundleIdentifier": "d", "path": "/System/Library/CoreServices/B.app"}))
        self.assertFalse(user_facing({"bundleIdentifier": "com.apple.ActivityMessagesApp", "path": "/Applications/A.app"}))
        self.assertFalse(user_facing({"bundleIdentifier": "h", "isHidden": True}))
        self.assertFalse(user_facing({"name": "no id"}))


if __name__ == "__main__":
    unittest.main()
