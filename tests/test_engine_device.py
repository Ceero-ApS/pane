"""Device-free check of which device the MCP engine opens: `python -m unittest tests.test_engine_device -v`."""
import asyncio, unittest
from unittest import mock

from iphone_mcp import engine


class OpenPicksTheIPhone(unittest.TestCase):
    def _tunnel_args(self, on_usb, udid=None):
        with mock.patch.dict("os.environ"), \
             mock.patch.object(engine, "usb_iphone", mock.AsyncMock(return_value=on_usb)), \
             mock.patch.object(engine, "UserspaceRsdTunnel", side_effect=OSError("stop here")) as tunnel:
            engine.os.environ.pop("IPHONE_MCP_UDID", None)
            with self.assertRaises(OSError):
                asyncio.run(engine.Device(udid)._open())
        return tunnel.call_args.kwargs

    def test_iphone_on_usb(self):
        self.assertEqual(self._tunnel_args("phone"), {"serial": "phone", "remotepairing": False})

    def test_no_iphone_on_usb_uses_wifi(self):
        self.assertEqual(self._tunnel_args(None), {"serial": None, "remotepairing": True})

    def test_chosen_phone_over_wifi(self):
        self.assertEqual(self._tunnel_args(None, "phone"), {"serial": "phone", "remotepairing": True})


if __name__ == "__main__":
    unittest.main()
