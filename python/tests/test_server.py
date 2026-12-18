import asyncio
import json
import socket
import unittest

import websockets

from camboard.app import build_parser, settings_from_args
from camboard.control import DeviceController
from camboard.server import BridgeServer


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class SettingsTest(unittest.TestCase):
    def test_serve_flags_are_applied(self):
        args = build_parser().parse_args([
            "--serve", "--bridge-only", "--port", "9123", "--http-port", "9124", "--calibrate"
        ])
        settings = settings_from_args(args)
        self.assertTrue(settings.serve)
        self.assertTrue(settings.bridge_only)
        self.assertTrue(settings.calibrate)
        self.assertEqual(settings.port, 9123)
        self.assertEqual(settings.http_port, 9124)

    def test_settings_include_bridge_fields(self):
        from camboard.config import Settings
        settings = Settings()
        self.assertEqual(settings.http_port, 8080)
        self.assertFalse(settings.calibrate)
        self.assertFalse(settings.bridge_only)


class BridgeServerTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.port = free_port()
        controller = DeviceController(enabled=True, dry_run=True)
        self.server = BridgeServer(controller, host="127.0.0.1", port=self.port, token="secret-token")
        self.token = self.server.start()

    async def asyncTearDown(self):
        self.server.stop()
        await asyncio.sleep(0.05)

    async def test_handshake_and_command(self):
        async with websockets.connect(f"ws://127.0.0.1:{self.port}") as ws:
            await ws.send(json.dumps({
                "type": "hello", "token": self.token, "client": "test", "version": 2
            }))
            welcome = json.loads(await ws.recv())
            self.assertEqual(welcome["type"], "welcome")
            self.assertTrue(welcome["device"]["dryRun"])
            await ws.send(json.dumps({"type": "cmd", "id": 1, "action": "ping", "args": {}}))
            reply = json.loads(await ws.recv())
            self.assertEqual(reply, {"type": "ack", "id": 1, "result": "pong"})
            await ws.send(json.dumps({
                "type": "cmd", "id": 2, "action": "pointer.move", "args": {"x": 0.5, "y": 0.5}
            }))
            moved = json.loads(await ws.recv())
            self.assertEqual(moved["type"], "ack")
            self.assertTrue(moved["result"])

    async def test_rejects_invalid_token(self):
        async with websockets.connect(f"ws://127.0.0.1:{self.port}") as ws:
            await ws.send(json.dumps({"type": "hello", "token": "wrong", "client": "test"}))
            reply = json.loads(await ws.recv())
            self.assertEqual(reply["type"], "error")
            self.assertEqual(reply["message"], "invalid token")


if __name__ == "__main__":
    unittest.main()
