#!/usr/bin/env python3
"""CamBoard standalone device-control bridge.

Run:
    python camboard_bridge.py

Then open http://127.0.0.1:8080/ on this computer and paste the pairing token
printed in the console. For the full CamBoard web app, point it at
ws://127.0.0.1:8765 with the same token.

Optional dependencies for real device control:
    pip install pyautogui pillow
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import hmac
import importlib.util
import json
import platform
import secrets
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

_pyautogui = None
_pyautogui_checked = False


def load_pyautogui():
    global _pyautogui, _pyautogui_checked
    if not _pyautogui_checked:
        _pyautogui_checked = True
        try:
            import pyautogui as module
            module.FAILSAFE = False
            module.PAUSE = 0
            _pyautogui = module
        except Exception:
            _pyautogui = None
    return _pyautogui


VK_WIN = {
    "enter": 0x0D, "return": 0x0D, "esc": 0x1B, "escape": 0x1B, "tab": 0x09,
    "space": 0x20, "backspace": 0x08, "delete": 0x2E, "del": 0x2E,
    "left": 0x25, "up": 0x26, "right": 0x27, "down": 0x28,
    "home": 0x24, "end": 0x23, "pageup": 0x21, "pagedown": 0x22,
    "shift": 0x10, "ctrl": 0x11, "control": 0x11, "alt": 0x12, "win": 0x5B,
    "f5": 0x74, "volumeup": 0xAF, "volumedown": 0xAE, "volumemute": 0xAD,
    "playpause": 0xB3, "nexttrack": 0xB0, "prevtrack": 0xB1, "stop": 0xB2,
}
XDO_KEYS = {
    "enter": "Return", "return": "Return", "esc": "Escape", "escape": "Escape",
    "tab": "Tab", "space": "space", "backspace": "BackSpace", "delete": "Delete",
    "left": "Left", "up": "Up", "right": "Right", "down": "Down",
    "ctrl": "ctrl", "control": "ctrl", "alt": "alt", "shift": "shift", "win": "super",
    "f5": "F5", "volumeup": "XF86AudioRaiseVolume", "volumedown": "XF86AudioLowerVolume",
    "volumemute": "XF86AudioMute", "playpause": "XF86AudioPlay", "nexttrack": "XF86AudioNext",
    "prevtrack": "XF86AudioPrev", "stop": "XF86AudioStop",
}


try:
    from PIL import ImageGrab
except Exception:
    ImageGrab = None

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
SYSTEM = platform.system()
ALLOWLIST = ["notepad", "calculator", "calc", "firefox", "chrome", "code", "vlc"]


def local_ip() -> str:
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.connect(("8.8.8.8", 80))
        address = sock.getsockname()[0]
        sock.close()
        return address
    except OSError:
        return "127.0.0.1"


def run_quiet(command: list[str]) -> bool:
    if not shutil.which(command[0]):
        return False
    try:
        subprocess.run(command, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=6)
        return True
    except (OSError, subprocess.SubprocessError):
        return False


class Controller:
    def __init__(self, dry_run: bool = False):
        self.dry_run = dry_run
        self.log: list[str] = []

    def backend_name(self) -> str:
        if self.dry_run:
            return "dry-run"
        if importlib.util.find_spec("pyautogui") is not None:
            return "pyautogui"
        if SYSTEM == "Windows":
            return "native-windows"
        if SYSTEM == "Linux" and shutil.which("xdotool"):
            return "xdotool"
        return "none"

    def screen_size(self) -> tuple[int, int]:
        if self.dry_run:
            return (1920, 1080)
        if SYSTEM == "Windows":
            try:
                import ctypes
                user32 = ctypes.windll.user32
                return (int(user32.GetSystemMetrics(0)), int(user32.GetSystemMetrics(1)))
            except Exception:
                pass
        if SYSTEM == "Linux" and shutil.which("xdotool"):
            try:
                out = subprocess.check_output(["xdotool", "getdisplaygeometry"], text=True, timeout=3).split()
                if len(out) == 2:
                    return (int(out[0]), int(out[1]))
            except Exception:
                pass
        pg = load_pyautogui()
        if pg:
            try:
                return pg.size()
            except Exception:
                pass
        return (1920, 1080)

    def _win_key(self, key: str) -> bool:
        import ctypes
        user32 = ctypes.windll.user32
        name = str(key).lower()
        vk = VK_WIN.get(name)
        if vk is None and len(name) == 1:
            vk = ord(name.upper()) if name.isalnum() else user32.VkKeyScanW(ord(name)) & 0xFF
        if not vk:
            return False
        user32.keybd_event(vk, 0, 0, 0)
        user32.keybd_event(vk, 0, 2, 0)
        return True

    def _xdo_key(self, key: str) -> bool:
        name = str(key).lower()
        return run_quiet(["xdotool", "key", XDO_KEYS.get(name, name)])

    def _press_key(self, key: str) -> bool:
        pg = load_pyautogui()
        if pg:
            try:
                pg.press(key)
                return True
            except Exception:
                pass
        if SYSTEM == "Windows":
            return self._win_key(key)
        if SYSTEM == "Linux" and shutil.which("xdotool"):
            return self._xdo_key(key)
        return False

    def _hotkey(self, keys: list) -> bool:
        pg = load_pyautogui()
        if pg:
            try:
                pg.hotkey(*keys)
                return True
            except Exception:
                pass
        if SYSTEM == "Windows":
            import ctypes
            user32 = ctypes.windll.user32
            vks = []
            for key in keys:
                name = str(key).lower()
                vk = VK_WIN.get(name)
                if vk is None and len(name) == 1:
                    vk = ord(name.upper())
                if vk:
                    vks.append(vk)
            if not vks:
                return False
            for vk in vks:
                user32.keybd_event(vk, 0, 0, 0)
            for vk in reversed(vks):
                user32.keybd_event(vk, 0, 2, 0)
            return True
        if SYSTEM == "Linux" and shutil.which("xdotool"):
            combo = "+".join(XDO_KEYS.get(str(k).lower(), str(k)) for k in keys)
            return run_quiet(["xdotool", "key", combo])
        return False

    def _mouse(self, button: str, down: bool) -> bool:
        pg = load_pyautogui()
        if pg:
            try:
                (pg.mouseDown if down else pg.mouseUp)(button=button, _pause=False)
                return True
            except Exception:
                pass
        if SYSTEM == "Windows":
            import ctypes
            user32 = ctypes.windll.user32
            flags = {
                ("left", True): 0x0002, ("left", False): 0x0004,
                ("right", True): 0x0008, ("right", False): 0x0010,
                ("middle", True): 0x0020, ("middle", False): 0x0040,
            }
            flag = flags.get((button, down))
            if flag:
                user32.mouse_event(flag, 0, 0, 0, 0)
                return True
            return False
        if SYSTEM == "Linux" and shutil.which("xdotool"):
            num = {"left": "1", "middle": "2", "right": "3"}.get(button, "1")
            return run_quiet(["xdotool", "mousedown" if down else "mouseup", num])
        return False

    def _noop(self, label: str) -> bool:
        self.log.append(label)
        self.log = self.log[-200:]
        return bool(self.dry_run)

    def _require(self) -> None:
        if self.dry_run:
            return
        if load_pyautogui() is not None:
            return
        if SYSTEM == "Windows":
            return
        if SYSTEM == "Linux" and shutil.which("xdotool"):
            return
        raise RuntimeError("No input backend available. Install with: pip install pyautogui pillow (or xdotool on Linux)")

    def execute(self, action: str, args: dict) -> object:
        handlers = {
            "pointer.move": lambda: self.move(args),
            "pointer.click": lambda: self.click(args.get("button", "left")),
            "pointer.doubleclick": lambda: self.double_click(),
            "pointer.down": lambda: self.mouse_down(args.get("button", "left")),
            "pointer.up": lambda: self.mouse_up(args.get("button", "left")),
            "pointer.scroll": lambda: self.scroll(args),
            "key.tap": lambda: self.key_tap(str(args.get("key", ""))),
            "key.combo": lambda: self.key_combo(list(args.get("keys", []))),
            "key.type": lambda: self.type_text(str(args.get("text", ""))),
            "media.playpause": lambda: self.media("playpause"),
            "media.next": lambda: self.media("next"),
            "media.prev": lambda: self.media("prev"),
            "media.stop": lambda: self.media("stop"),
            "volume.set": lambda: self.volume("set", args.get("value", 50)),
            "volume.up": lambda: self.volume("up"),
            "volume.down": lambda: self.volume("down"),
            "volume.mute": lambda: self.volume("mute"),
            "brightness.set": lambda: self.brightness("set", args.get("value", 70)),
            "brightness.up": lambda: self.brightness("up"),
            "brightness.down": lambda: self.brightness("down"),
            "screenshot": lambda: self.screenshot(),
            "launch": lambda: self.launch(str(args.get("app", ""))),
            "lock": lambda: self.lock(),
            "notify": lambda: True,
            "clipboard.set": lambda: self.clipboard(str(args.get("text", ""))),
            "window.minimize": lambda: self.key_combo(["win", "down"]),
            "window.maximize": lambda: self.key_combo(["win", "up"]),
            "window.focus": lambda: self.key_combo(["alt", "tab"]),
            "present.start": lambda: self.key_tap("f5"),
            "present.end": lambda: self.key_tap("esc"),
            "present.next": lambda: self.key_tap("right"),
            "present.prev": lambda: self.key_tap("left"),
            "present.black": lambda: self.key_tap("b"),
            "screen.info": self.screen_info,
            "ping": lambda: "pong",
        }
        handler = handlers.get(action)
        if handler is None:
            raise ValueError(f"Unknown control action: {action}")
        return handler()

    def move(self, args: dict) -> bool:
        width, height = self.screen_size()
        px = int(float(args.get("x", 0)) * width)
        py = int(float(args.get("y", 0)) * height)
        self._noop(f"move {px},{py}")
        if not self.dry_run:
            self._require()
            pg = load_pyautogui()
            if pg:
                pg.moveTo(px, py, _pause=False)
            elif SYSTEM == "Windows":
                import ctypes
                ctypes.windll.user32.SetCursorPos(px, py)
            elif shutil.which("xdotool"):
                run_quiet(["xdotool", "mousemove", str(px), str(py)])
        return True

    def click(self, button: str = "left") -> bool:
        self._noop(f"click {button}")
        if not self.dry_run:
            self._require()
            if not self._mouse(button, True) or not self._mouse(button, False):
                return False
        return True

    def double_click(self) -> bool:
        self._noop("doubleclick")
        if not self.dry_run:
            self._require()
            pg = load_pyautogui()
            if pg:
                pg.doubleClick(_pause=False)
            elif SYSTEM == "Windows":
                self._mouse("left", True); self._mouse("left", False)
                time.sleep(0.08)
                self._mouse("left", True); self._mouse("left", False)
            elif shutil.which("xdotool"):
                run_quiet(["xdotool", "click", "--repeat", "2", "--delay", "100", "1"])
        return True

    def mouse_down(self, button: str = "left") -> bool:
        self._noop(f"down {button}")
        if not self.dry_run:
            self._require()
            return self._mouse(button, True)
        return True

    def mouse_up(self, button: str = "left") -> bool:
        self._noop(f"up {button}")
        if not self.dry_run:
            self._require()
            return self._mouse(button, False)
        return True

    def scroll(self, args: dict) -> bool:
        dy = int(args.get("dy", 0))
        self._noop(f"scroll {dy}")
        if not self.dry_run:
            self._require()
            pg = load_pyautogui()
            if pg:
                clicks = int(dy / 120) if abs(dy) >= 120 else (1 if dy > 0 else -1 if dy < 0 else 0)
                if clicks:
                    pg.scroll(clicks, _pause=False)
            elif SYSTEM == "Windows":
                import ctypes
                clicks = int(dy / 120) if abs(dy) >= 120 else (1 if dy > 0 else -1 if dy < 0 else 0)
                if clicks:
                    ctypes.windll.user32.mouse_event(0x0800, 0, 0, clicks * 120, 0)
            elif shutil.which("xdotool"):
                clicks = int(dy / 120) if abs(dy) >= 120 else (1 if dy > 0 else -1 if dy < 0 else 0)
                for _ in range(abs(clicks)):
                    run_quiet(["xdotool", "click", "4" if clicks > 0 else "5"])
        return True

    def key_tap(self, key: str) -> bool:
        if not key:
            return False
        self._noop(f"key {key}")
        if not self.dry_run:
            self._require()
            return self._press_key(key)
        return True

    def key_combo(self, keys: list) -> bool:
        if not keys:
            return False
        self._noop(f"combo {'+'.join(keys)}")
        if not self.dry_run:
            self._require()
            return self._hotkey(keys)
        return True

    def type_text(self, text: str) -> bool:
        self._noop(f"type {len(text)} chars")
        if not self.dry_run:
            self._require()
            pg = load_pyautogui()
            if pg:
                pg.typewrite(text, interval=0.01)
            elif SYSTEM == "Windows":
                self.clipboard(text)
                self._hotkey(["ctrl", "v"])
            elif shutil.which("xdotool"):
                run_quiet(["xdotool", "type", "--clearmodifiers", "--delay", "10", text])
        return True

    def media(self, command: str) -> bool:
        self._noop(f"media {command}")
        if self.dry_run:
            return True
        self._require()
        keys = {"playpause": "playpause", "next": "nexttrack", "prev": "prevtrack", "stop": "stop"}
        if self._press_key(keys.get(command, command)):
            return True
        if SYSTEM == "Linux" and shutil.which("playerctl"):
            return run_quiet(["playerctl", "play-pause" if command == "playpause" else command])
        return False

    def volume(self, command: str, value) -> bool:
        self._noop(f"volume {command}")
        if self.dry_run:
            return True
        self._require()
        keys = {"up": "volumeup", "down": "volumedown", "mute": "volumemute"}
        if command in keys and self._press_key(keys[command]):
            return True
        if SYSTEM == "Linux":
            if shutil.which("pactl"):
                mapping = {
                    "up": ["pactl", "set-sink-volume", "@DEFAULT_SINK@", "+5%"],
                    "down": ["pactl", "set-sink-volume", "@DEFAULT_SINK@", "-5%"],
                    "mute": ["pactl", "set-sink-mute", "@DEFAULT_SINK@", "toggle"],
                }
                if command in mapping:
                    return run_quiet(mapping[command])
                if command == "set":
                    return run_quiet(["pactl", "set-sink-volume", "@DEFAULT_SINK@", f"{int(value)}%"])
        return False

    def brightness(self, command: str, value) -> bool:
        self._noop(f"brightness {command}")
        if self.dry_run:
            return True
        if SYSTEM == "Linux":
            if shutil.which("brightnessctl"):
                if command == "set":
                    return run_quiet(["brightnessctl", "set", f"{int(value)}%"])
                return run_quiet(["brightnessctl", "set", "10%+" if command == "up" else "10%-"])
            if shutil.which("xrandr") and command in {"up", "down"}:
                return run_quiet(["xrandr", "--brightness", "1.0" if command == "up" else "0.6"])
        return False

    def screenshot(self) -> str | None:
        target = Path.cwd() / f"camboard-shot-{int(time.time())}.png"
        self._noop(f"screenshot {target}")
        if self.dry_run or ImageGrab is None:
            return None
        try:
            ImageGrab.grab().save(target)
            return str(target)
        except Exception:
            return None

    def launch(self, app: str) -> bool:
        name = Path(app).name
        if not name or name not in ALLOWLIST:
            return False
        self._noop(f"launch {name}")
        if self.dry_run:
            return True
        try:
            subprocess.Popen([name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return True
        except OSError:
            return False

    def lock(self) -> bool:
        self._noop("lock")
        if self.dry_run:
            return True
        if SYSTEM == "Windows":
            return run_quiet(["rundll32.exe", "user32.dll,LockWorkStation"])
        if SYSTEM == "Linux":
            for command in (["loginctl", "lock-session"], ["xdg-screensaver", "lock"], ["dm-tool", "lock"]):
                if run_quiet(command):
                    return True
        if SYSTEM == "Darwin":
            return run_quiet(["pmset", "displaysleepnow"])
        return False

    def clipboard(self, text: str) -> bool:
        self._noop("clipboard")
        if self.dry_run:
            return True
        try:
            import tkinter
            root = tkinter.Tk()
            root.withdraw()
            root.clipboard_clear()
            root.clipboard_append(text)
            root.update()
            root.destroy()
            return True
        except Exception:
            return False

    def screen_info(self) -> dict:
        width, height = self.screen_size()
        return {
            "width": width,
            "height": height,
            "platform": SYSTEM,
            "python": sys.version.split()[0],
            "pyautogui": importlib.util.find_spec("pyautogui") is not None,
            "backend": self.backend_name(),
            "dry_run": self.dry_run,
        }


def recv_exact(conn: socket.socket, size: int) -> bytes:
    data = bytearray()
    while len(data) < size:
        chunk = conn.recv(size - len(data))
        if not chunk:
            raise ConnectionError("socket closed")
        data.extend(chunk)
    return bytes(data)


def read_frame(conn: socket.socket) -> tuple[bool, int, bytes]:
    first, second = recv_exact(conn, 2)
    fin = bool(first & 0x80)
    opcode = first & 0x0F
    masked = bool(second & 0x80)
    length = second & 0x7F
    if length == 126:
        length = struct.unpack("!H", recv_exact(conn, 2))[0]
    elif length == 127:
        length = struct.unpack("!Q", recv_exact(conn, 8))[0]
    if length > 20 * 1024 * 1024:
        raise ValueError("frame too large")
    mask = recv_exact(conn, 4) if masked else b""
    payload = bytearray(recv_exact(conn, length)) if length else bytearray()
    if masked:
        for index in range(length):
            payload[index] ^= mask[index % 4]
    return fin, opcode, bytes(payload)


def send_frame(conn: socket.socket, opcode: int, payload: bytes = b"") -> None:
    header = bytearray([0x80 | opcode])
    length = len(payload)
    if length < 126:
        header.append(length)
    elif length < 65536:
        header.append(126)
        header.extend(struct.pack("!H", length))
    else:
        header.append(127)
        header.extend(struct.pack("!Q", length))
    conn.sendall(bytes(header) + payload)


def send_json(conn: socket.socket, payload: dict) -> None:
    send_frame(conn, 0x1, json.dumps(payload).encode("utf-8"))


def ws_handshake(conn: socket.socket) -> bool:
    raw = bytearray()
    while b"\r\n\r\n" not in raw:
        chunk = conn.recv(4096)
        if not chunk:
            return False
        raw.extend(chunk)
        if len(raw) > 65536:
            return False
    text = raw.split(b"\r\n\r\n", 1)[0].decode("latin1")
    headers = {}
    for line in text.split("\r\n")[1:]:
        if ":" in line:
            key, value = line.split(":", 1)
            headers[key.strip().lower()] = value.strip()
    key = headers.get("sec-websocket-key")
    if not key:
        conn.sendall(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
        return False
    accept = base64.b64encode(hashlib.sha1((key + GUID).encode("ascii")).digest()).decode("ascii")
    conn.sendall((
        "HTTP/1.1 101 Switching Protocols\r\n"
        "Upgrade: websocket\r\n"
        "Connection: Upgrade\r\n"
        f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
    ).encode("ascii"))
    return True


def handle_client(conn: socket.socket, controller: Controller, token: str) -> None:
    try:
        conn.settimeout(None)
        if not ws_handshake(conn):
            return
        authorized = False
        fragments = bytearray()
        while True:
            fin, opcode, payload = read_frame(conn)
            if opcode == 0x8:
                send_frame(conn, 0x8)
                return
            if opcode == 0x9:
                send_frame(conn, 0xA, payload)
                continue
            if opcode == 0xA:
                continue
            if opcode == 0x1:
                fragments = bytearray(payload)
            elif opcode == 0x0:
                fragments.extend(payload)
            else:
                continue
            if not fin:
                continue
            text = fragments.decode("utf-8", errors="replace")
            fragments = bytearray()
            try:
                message = json.loads(text)
            except json.JSONDecodeError:
                send_json(conn, {"type": "error", "message": "invalid json"})
                continue
            kind = message.get("type")
            if kind == "hello":
                supplied = str(message.get("token", ""))
                if not supplied or not hmac.compare_digest(supplied, token):
                    send_json(conn, {"type": "error", "message": "invalid token"})
                    send_frame(conn, 0x8)
                    return
                authorized = True
                info = controller.screen_info()
                send_json(conn, {
                    "type": "welcome",
                    "device": {
                        "host": local_ip(),
                        "screen": {"width": info["width"], "height": info["height"]},
                        "platform": info["platform"],
                        "dryRun": info["dry_run"],
                        "backend": info.get("backend", "unknown"),
                        "allowlist": ALLOWLIST,
                    },
                })
                continue
            if not authorized:
                send_json(conn, {"type": "error", "message": "not authorized"})
                continue
            if kind != "cmd":
                continue
            identifier = message.get("id")
            action = str(message.get("action", ""))
            args = message.get("args") or {}
            try:
                result = controller.execute(action, args)
                send_json(conn, {"type": "ack", "id": identifier, "result": result})
            except Exception as error:
                send_json(conn, {"type": "error", "id": identifier, "message": str(error)})
    except Exception:
        pass
    finally:
        try:
            conn.close()
        except OSError:
            pass


def serve_ws(host: str, port: int, controller: Controller, token: str) -> None:
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((host, port))
    server.listen(8)
    while True:
        conn, _ = server.accept()
        threading.Thread(target=handle_client, args=(conn, controller, token), daemon=True).start()


UI_HTML = r"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>CamBoard Bridge</title>
<style>
:root{color-scheme:dark}*{box-sizing:border-box}body{margin:0;background:#0c111d;color:#e5edf9;font:15px system-ui,Segoe UI,sans-serif}
main{max-width:760px;margin:0 auto;padding:28px 18px 48px}h1{font-size:22px;margin:0 0 6px}p{color:#93a4bf;margin:6px 0 16px;line-height:1.5}
.card{background:#121a2a;border:1px solid #24324a;border-radius:14px;padding:16px;margin:12px 0}
label{display:block;font-size:12px;color:#9fb0c9;margin:0 0 5px}input{width:100%;padding:10px;border-radius:9px;border:1px solid #2a3a55;background:#0b1220;color:#fff}
.row{display:flex;gap:8px;flex-wrap:wrap;margin-top:10px}button{padding:9px 12px;border-radius:9px;border:1px solid #2e405e;background:#1a263b;color:#e5edf9;cursor:pointer}
button.primary{background:#2563eb;border-color:#2563eb}button:disabled{opacity:.45;cursor:default}.chip{display:inline-block;padding:3px 9px;border-radius:999px;background:#26344d;font-size:12px}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(110px,1fr));gap:8px;margin-top:10px}.pad{height:150px;border:1px dashed #345072;border-radius:12px;display:grid;place-items:center;color:#7f93b2;margin-top:10px;cursor:crosshair;user-select:none}
pre{white-space:pre-wrap;color:#8fe3b0;font-size:12px;margin:10px 0 0;max-height:100px;overflow:auto}
</style></head><body><main>
<h1>CamBoard Bridge</h1>
<p>Standalone device-control bridge. Keep <code>camboard_bridge.py</code> running, paste the pairing token from its console, and connect.</p>
<div class="card"><label>Bridge WebSocket URL</label><input id="url" value="ws://127.0.0.1:8765">
<label style="margin-top:10px">Pairing token</label><input id="token" type="password" placeholder="token from the console">
<div class="row"><button class="primary" id="connect">Connect</button><button id="disconnect">Disconnect</button><span class="chip" id="state">offline</span></div>
<pre id="log">Not connected.</pre></div>
<div class="card"><label>Pointer pad — move/click</label><div class="pad" id="pad">Move here then click to position pointer</div>
<div class="row"><button data-cmd="pointer.click">Left click</button><button data-cmd="pointer.doubleclick">Double click</button><button data-cmd="pointer.click" data-args='{"button":"right"}'>Right click</button></div></div>
<div class="card"><label>Media / system</label><div class="grid">
<button data-cmd="media.prev">⏮</button><button data-cmd="media.playpause">⏯</button><button data-cmd="media.next">⏭</button><button data-cmd="media.stop">Stop</button>
<button data-cmd="volume.up">Vol +</button><button data-cmd="volume.down">Vol −</button><button data-cmd="volume.mute">Mute</button>
<button data-cmd="brightness.up">Bright +</button><button data-cmd="brightness.down">Bright −</button>
<button data-cmd="screenshot">Screenshot</button><button data-cmd="lock">Lock screen</button>
<button data-cmd="present.prev">Slide prev</button><button data-cmd="present.next">Slide next</button><button data-cmd="present.black">Blank</button><button data-cmd="present.start">Start show</button><button data-cmd="present.end">End show</button>
<button data-cmd="window.minimize">Minimize</button><button data-cmd="window.maximize">Maximize</button><button data-cmd="window.focus">Switch window</button>
</div></div>
<div class="card"><label>Type text on the device</label><div class="row"><input id="text" placeholder="Type text..."><button id="sendText">Type</button></div>
<label style="margin-top:10px">Launch app (notepad, calculator, chrome, code, vlc...)</label><div class="row"><input id="app" placeholder="notepad"><button id="launch">Go</button></div></div>
</main><script>
let ws=null,seq=0;
const $=id=>document.getElementById(id);
const log=t=>{$('log').textContent=t};
const send=(action,args={})=>{if(!ws||ws.readyState!==1){log('Not connected');return}ws.send(JSON.stringify({type:'cmd',id:++seq,action,args}))};
$('connect').onclick=()=>{try{ws=new WebSocket($('url').value.trim()||'ws://127.0.0.1:8765')}catch(e){log(e.message);return}
 ws.onopen=()=>{log('Connecting...');ws.send(JSON.stringify({type:'hello',token:$('token').value.trim(),client:'standalone',version:2}))};
 ws.onmessage=e=>{let m;try{m=JSON.parse(e.data)}catch{return}
  if(m.type==='welcome'){$('state').textContent='linked';log('Connected to '+(m.device?.host||'device')+' · '+m.device.screen.width+'×'+m.device.screen.height)}
  else if(m.type==='ack')log('OK: '+JSON.stringify(m.result??true));
  else if(m.type==='error'){log('Error: '+m.message);if(!m.id)$('state').textContent='offline'}};
 ws.onerror=()=>{log('Connection failed — is camboard_bridge.py running?');$('state').textContent='offline'};
 ws.onclose=()=>{if($('state').textContent!=='offline'){$('state').textContent='offline'};log('Disconnected')}};
$('disconnect').onclick=()=>{try{ws?.close()}catch{}};
document.querySelectorAll('[data-cmd]').forEach(b=>b.onclick=()=>{let a={};try{a=JSON.parse(b.dataset.args||'{}')}catch{}send(b.dataset.cmd,a)});
const pad=$('pad');pad.onclick=e=>{const r=pad.getBoundingClientRect();send('pointer.move',{x:(e.clientX-r.left)/r.width,y:(e.clientY-r.top)/r.height});send('pointer.click',{button:'left'})};
$('sendText').onclick=()=>send('key.type',{text:$('text').value});
$('launch').onclick=()=>send('launch',{app:$('app').value.trim()});
</script></body></html>"""


class UIHandler(BaseHTTPRequestHandler):
    def log_message(self, *args) -> None:
        pass

    def do_GET(self) -> None:
        if self.path.split("?", 1)[0] in ("/", "/index.html"):
            body = UI_HTML.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path.split("?", 1)[0] == "/health":
            body = b'{"ok":true}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_error(404)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="CamBoard standalone device-control bridge")
    parser.add_argument("--host", default="127.0.0.1", help="bind host (use 0.0.0.0 for LAN access)")
    parser.add_argument("--port", type=int, default=8765, help="WebSocket port")
    parser.add_argument("--http-port", type=int, default=8080, help="local control-panel HTTP port")
    parser.add_argument("--token", default="", help="pairing token (default: random each run)")
    parser.add_argument("--dry-run", action="store_true", help="log actions without performing them")
    parser.add_argument("--no-ui", action="store_true", help="disable the local HTTP control panel")
    args = parser.parse_args(argv)
    token = args.token or secrets.token_urlsafe(6)
    controller = Controller(dry_run=args.dry_run)

    ws_thread = threading.Thread(
        target=serve_ws, args=(args.host, args.port, controller, token),
        name="camboard-bridge-ws", daemon=True,
    )
    ws_thread.start()
    time.sleep(0.25)
    if not ws_thread.is_alive():
        print(f"Bridge failed to bind {args.host}:{args.port}", file=sys.stderr)
        return 4

    http_server = None
    if not args.no_ui:
        try:
            http_server = ThreadingHTTPServer((args.host, args.http_port), UIHandler)
            threading.Thread(target=http_server.serve_forever, name="camboard-bridge-http", daemon=True).start()
        except OSError as error:
            print(f"Control panel not started on port {args.http_port}: {error}", file=sys.stderr)

    lan = "0.0.0.0" if args.host == "0.0.0.0" else local_ip()
    print("CamBoard standalone bridge")
    print(f"  WebSocket: ws://{args.host}:{args.port}  (LAN ws://{lan}:{args.port})")
    if http_server is not None:
        print(f"  Control panel: http://127.0.0.1:{args.http_port}/")
        print(f"  Full hosted app bridge URL: ws://127.0.0.1:{args.port}")
    print(f"  Pairing token: {token}")
    print(f"  Control backend: {controller.backend_name()}")
    if controller.backend_name() == "none" and not args.dry_run:
        print("  NOTE: no input backend found; install pyautogui/pillow or xdotool.", file=sys.stderr)
        print("        pip install pyautogui pillow", file=sys.stderr)
    print("  Keep this window open. Press Ctrl+C to stop.", flush=True)
    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        print("\nStopped.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
