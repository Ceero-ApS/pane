"""SIGTERM must end the mirror server, whether it is mid-session or between sessions (no iPhone needed).

A server that only ended the session and reconnected left Pane hanging on quit.
"""

import asyncio
import contextlib
import os
import signal
import unittest
from unittest import mock

from iphone_mcp import mirror


class FakeServer:
    """Stands in for MirrorServer: like the real serve(), takes over SIGTERM and returns when it arrives."""

    def __init__(self, *a, **kw):
        self._device_disconnected = asyncio.Event()

    async def serve(self):
        stop = asyncio.Event()
        asyncio.get_running_loop().add_signal_handler(signal.SIGTERM, stop.set)
        os.kill(os.getpid(), signal.SIGTERM)
        await stop.wait()


class FakeApi:
    token = "t"

    def __init__(self, *a):
        pass

    async def start(self):
        return 1

    async def close(self):
        pass


@contextlib.asynccontextmanager
async def fake_tunnel():
    yield object()


class StopTest(unittest.TestCase):
    def test_sigterm_during_a_session_ends_run(self):
        async def pick(*a):
            return fake_tunnel(), "usb"

        async def no_lock(rsd):
            pass

        with mock.patch.multiple(mirror, pick_tunnel=pick, MirrorServer=FakeServer, PaneApi=FakeApi,
                                 _watch_lock=no_lock):
            asyncio.run(asyncio.wait_for(mirror.run(1, None, 0.1), 3))

    def test_sigterm_between_sessions_ends_run(self):
        async def pick(*a):
            os.kill(os.getpid(), signal.SIGTERM)
            await asyncio.sleep(10)

        async def go():
            with contextlib.suppress(asyncio.CancelledError):
                await mirror.run(1, None, 0.1)

        with mock.patch.object(mirror, "pick_tunnel", pick):
            asyncio.run(asyncio.wait_for(go(), 3))


if __name__ == "__main__":
    unittest.main()
