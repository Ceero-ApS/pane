"""Device-free checks for the startup logic in mirror.py: `.venv/bin/python -m unittest tests.test_mirror_state -v`."""
import asyncio, io, os, unittest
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
