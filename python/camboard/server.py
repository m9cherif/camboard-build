"""Bridge server: WebSocket device-control API plus a static file server for the web app."""

from __future__ import annotations

import asyncio
import functools
import json
import secrets
import socket
import threading
from dataclasses import dataclass, field
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

from .control import DeviceController

try:
    from websockets.asyncio.server import serve as ws_serve
except ImportError:  # pragma: no cover - websockets < 12
    from websockets.server import serve as ws_serve  # type: ignore


def local_ip() -> str:
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.connect(("8.8.8.8", 80))
        address = sock.getsockname()[0]
        sock.close()
        return address
    except OSError:
        return "127.0.0.1"


@dataclass
class BridgeServer:
    controller: DeviceController
    host: str = "0.0.0.0"
    port: int = 8765
    token: str = ""
    static_root: Path | None = None
    http_port: int | None = None
    _loop: asyncio.AbstractEventLoop | None = field(default=None, init=False, repr=False)
    _server: Any = field(default=None, init=False, repr=False)
    _http: ThreadingHTTPServer | None = field(default=None, init=False, repr=False)
    _ready: threading.Event = field(default_factory=threading.Event, init=False, repr=False)
    _error: str = field(default="", init=False, repr=False)

    def __post_init__(self) -> None:
        if not self.token:
            self.token = secrets.token_urlsafe(6)

    def _authorize(self, token: str | None) -> bool:
        return bool(token) and secrets.compare_digest(str(token), self.token)

    async def _handler(self, websocket) -> None:
        authorized = False
        try:
            async for message in websocket:
                try:
                    payload = json.loads(message)
                except json.JSONDecodeError:
                    await websocket.send(json.dumps({"type": "error", "message": "invalid json"}))
                    continue
                kind = payload.get("type")
                if kind == "hello":
                    if not self._authorize(payload.get("token")):
                        await websocket.send(json.dumps({"type": "error", "message": "invalid token"}))
                        await websocket.close()
                        return
                    authorized = True
                    info = self.controller.screen_info()
                    await websocket.send(json.dumps({
                        "type": "welcome",
                        "device": {"host": local_ip(), "screen": {"width": info["width"], "height": info["height"]}, "platform": info["platform"], "dryRun": info["dry_run"], "allowlist": self.controller.allowlist},
                    }))
                    continue
                if not authorized:
                    await websocket.send(json.dumps({"type": "error", "message": "not authorized"}))
                    continue
                if kind != "cmd":
                    continue
                identifier = payload.get("id")
                action = payload.get("action", "")
                args = payload.get("args", {}) or {}
                try:
                    result = await asyncio.to_thread(self.controller.execute, action, args)
                    await websocket.send(json.dumps({"type": "ack", "id": identifier, "result": result}))
                except Exception as error:  # noqa: BLE001 - report every failure back to the client
                    await websocket.send(json.dumps({"type": "error", "id": identifier, "message": str(error)}))
        except Exception:  # pragma: no cover - connection reset etc.
            pass

    async def _serve(self) -> None:
        try:
            self._server = await ws_serve(self._handler, self.host, self.port, ping_interval=20, ping_timeout=20)
        except Exception as error:  # noqa: BLE001 - report bind/startup failures
            self._error = str(error)
            self._ready.set()
            return
        self._ready.set()
        await self._server.wait_closed()

    def start(self, http_port: int | None = None) -> str:
        self._loop = asyncio.new_event_loop()

        def runner() -> None:
            asyncio.set_event_loop(self._loop)
            try:
                self._loop.run_until_complete(self._serve())
            except (OSError, RuntimeError):
                self._error = self._error or "WebSocket server stopped unexpectedly"
                self._ready.set()

        threading.Thread(target=runner, name="camboard-ws", daemon=True).start()
        self._ready.wait(3.0)
        if self._error:
            raise RuntimeError(self._error)
        if self._server is None:
            raise RuntimeError("WebSocket server did not start")
        if http_port and self.static_root:
            try:
                self._http = start_static_server(self.static_root, http_port, self.host)
            except OSError as error:
                raise RuntimeError(f"static server on port {http_port}: {error}") from error
        return self.token

    def stop(self) -> None:
        if self._loop and self._server is not None:
            self._loop.call_soon_threadsafe(self._server.close)
        if self._http is not None:
            self._http.shutdown()
            self._http = None


class _Handler(SimpleHTTPRequestHandler):
    def log_message(self, *args) -> None:  # silence request logging
        pass

    def end_headers(self) -> None:
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


def start_static_server(root: Path, port: int, host: str = "0.0.0.0") -> ThreadingHTTPServer:
    handler = functools.partial(_Handler, directory=str(root))
    server = ThreadingHTTPServer((host, port), handler)
    threading.Thread(target=server.serve_forever, name="camboard-http", daemon=True).start()
    return server
