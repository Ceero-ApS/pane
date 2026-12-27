"""Device-free checks for the startup logic in mirror.py: `.venv/bin/python -m unittest tests.test_mirror_state -v`."""
import asyncio, io, os, pathlib, plistlib, tempfile, unittest
from contextlib import redirect_stdout
from unittest import mock

from iphone_mcp import mirror


class StateLines(unittest.TestCase):
    def test_state_format(self):
        buf = io.StringIO()
        with redirect_stdout(buf):
            mirror.state("connecting", "wifi"); mirror.state("looking")
        self.assertEqual(buf.getvalue().splitlines(), ["MIRROR_STATE=connecting wifi", "MIRROR_STATE=looking"])


class MulticastProbe(unittest.TestCase):
    def _probe(self, exc):
        sock = mock.MagicMock(); sock.__enter__.return_value.sendto.side_effect = exc
        with mock.patch("socket.socket", return_value=sock):
            return mirror.multicast_blocked()

    def test_blocked_on_ehostunreach(self): self.assertTrue(self._probe(OSError(65, "No route to host")))
    def test_blocked_on_eperm(self): self.assertTrue(self._probe(OSError(1, "Operation not permitted")))
    def test_other_errors_are_not_blocked(self): self.assertFalse(self._probe(OSError(22, "Invalid argument")))
    def test_ok(self): self.assertFalse(self._probe(None))


class PickTunnel(unittest.TestCase):
    def test_wifi_blocked_raises_with_state(self):
        buf = io.StringIO()
        with mock.patch.object(mirror, "multicast_blocked", return_value=True), \
             mock.patch.object(mirror, "list_devices", mock.AsyncMock(return_value=[])), redirect_stdout(buf):
            with self.assertRaises(RuntimeError):
                asyncio.run(mirror.pick_tunnel(None, "auto"))
        self.assertIn("MIRROR_STATE=local-network-blocked", buf.getvalue())

    def _pick(self, transport, models, udid=None):
        """(transport used, serial given to the tunnel, serials whose Wi-Fi pairing was refreshed)."""
        devices = [mock.Mock(serial=s, is_usb=True, matches_udid=lambda u, s=s: u == s) for s in models]

        async def lockdown(serial, autopair):
            return mock.Mock(product_type=models[serial], close=mock.AsyncMock())

        with mock.patch.multiple(mirror, multicast_blocked=lambda: False, create_using_usbmux=lockdown,
                                 list_devices=mock.AsyncMock(return_value=devices),
                                 refresh_wifi_pairing=mock.DEFAULT, UserspaceRsdTunnel=mock.DEFAULT) as m, \
             redirect_stdout(io.StringIO()):
            _, used = asyncio.run(mirror.pick_tunnel(udid, transport))
        return used, m["UserspaceRsdTunnel"].call_args.kwargs["serial"], [c.args[0] for c in m["refresh_wifi_pairing"].call_args_list]

    def test_auto_ignores_an_ipad(self):
        self.assertEqual(self._pick("auto", {"pad": "iPad14,6"}), ("wifi", None, []))

    def test_auto_picks_the_iphone_next_to_an_ipad(self):
        self.assertEqual(self._pick("auto", {"pad": "iPad14,6", "phone": "iPhone18,2"}), ("usb", "phone", ["phone"]))

    def test_wifi_is_forced_with_an_iphone_on_usb(self):
        self.assertEqual(self._pick("wifi", {"phone": "iPhone18,2"}), ("wifi", None, ["phone"]))

    def test_usb_never_falls_back_to_an_ipad(self):
        with self.assertRaises(RuntimeError):
            self._pick("usb", {"pad": "iPad14,6"})


class WifiPairing(unittest.TestCase):
    def _refresh(self, record, connect_error=None):
        with tempfile.TemporaryDirectory() as d:
            path = pathlib.Path(d) / "remote_x.plist"
            path.write_bytes(plistlib.dumps(record))
            service = mock.Mock(identifier="HOST", pair_record=dict(record), pair_record_path=path,
                                connect=mock.AsyncMock(side_effect=connect_error), close=mock.AsyncMock())
            with mock.patch.object(mirror, "create_using_usbmux", mock.AsyncMock(return_value=mock.Mock(close=mock.AsyncMock()))), \
                 mock.patch.object(mirror.RemotePairingLockdownService, "create", mock.AsyncMock(return_value=service)):
                asyncio.run(mirror.refresh_wifi_pairing("phone"))
            service.close.assert_awaited()
            return plistlib.loads(path.read_bytes())

    def test_new_pairing_stores_the_host_identity(self):
        self.assertEqual(self._refresh({"private_key": b"k"}, mirror.RemotePairingCompletedError()),
                         {"private_key": b"k", "host_identifier": "HOST"})

    def test_failure_leaves_the_record_and_does_not_raise(self):
        self.assertEqual(self._refresh({"private_key": b"k"}, OSError("gone")), {"private_key": b"k"})


class ParentWatch(unittest.TestCase):
    def test_no_parent_pid_returns(self):
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("PANE_PARENT_PID", None)
            asyncio.run(asyncio.wait_for(mirror._exit_with_parent(), 1))


class RetryBackoff(unittest.TestCase):
    def test_fast_first_then_doubles_to_cap(self):
        self.assertEqual([mirror.retry_delay(n, 2.0) for n in range(1, 7)], [0.7, 2.0, 4.0, 8.0, 15.0, 15.0])

    def test_long_outage_and_slow_base(self):
        self.assertEqual(mirror.retry_delay(100_000, 2.0), 15.0)
        self.assertEqual(mirror.retry_delay(9, 30.0), 30.0)


if __name__ == "__main__":
    unittest.main()
