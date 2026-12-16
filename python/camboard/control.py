"""Full device control for the host running the agent: pointer, keyboard, media, volume, apps."""

from __future__ import annotations

import platform
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

try:
    import pyautogui
except Exception:  # pragma: no cover - headless servers usually lack it
    pyautogui = None

try:
    from PIL import ImageGrab
except Exception:  # pragma: no cover
    ImageGrab = None


SYSTEM = platform.system()


def _try(command: list[str]) -> bool:
    if shutil.which(command[0]) is None:
        return False
    try:
        subprocess.run(command, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=6)
        return True
    except (OSError, subprocess.SubprocessError):
        return False


@dataclass
class DeviceController:
    enabled: bool = True
    dry_run: bool = False
    allowlist: list[str] = field(default_factory=lambda: ["notepad", "calculator", "calc", "firefox", "chrome", "code", "vlc"])
    log: list[str] = field(default_factory=list, repr=False)
    last_error: str = ""

    def _record(self, action: str) -> None:
        self.log.append(action)
        if len(self.log) > 200:
            self.log = self.log[-200:]

    def available(self) -> bool:
        return bool(pyautogui) or self.dry_run

    def screen_size(self) -> tuple[int, int]:
        if pyautogui:
            return pyautogui.size()
        return (1920, 1080)

    def move(self, x: float, y: float) -> bool:
        if not self.enabled:
            return False
        width, height = self.screen_size()
        px, py = int(x * width), int(y * height)
        self._record(f"move {px},{py}")
        if self.dry_run or not pyautogui:
            return True
        try:
            pyautogui.moveTo(px, py, _pause=False)
            return True
        except Exception as error:  # pragma: no cover
            self.last_error = str(error)
            return False

    def click(self, button: str = "left") -> bool:
        if not self.enabled:
            return False
        self._record(f"click {button}")
        if self.dry_run or not pyautogui:
            return True
        try:
            pyautogui.click(button=button, _pause=False)
            return True
        except Exception as error:  # pragma: no cover
            self.last_error = str(error)
            return False

    def double_click(self) -> bool:
        self._record("doubleclick")
        if self.dry_run or not pyautogui:
            return True
        try:
            pyautogui.doubleClick(_pause=False)
            return True
        except Exception as error:  # pragma: no cover
            self.last_error = str(error)
            return False

    def pointer_down(self, button: str = "left") -> bool:
        self._record(f"down {button}")
        if self.dry_run or not pyautogui:
            return True
        try:
            pyautogui.mouseDown(button=button, _pause=False)
            return True
        except Exception as error:  # pragma: no cover
            self.last_error = str(error)
            return False

    def pointer_up(self, button: str = "left") -> bool:
        self._record(f"up {button}")
        if self.dry_run or not pyautogui:
            return True
        try:
            pyautogui.mouseUp(button=button, _pause=False)
            return True
        except Exception as error:  # pragma: no cover
            self.last_error = str(error)
            return False

    def scroll(self, dy: int, dx: int = 0) -> bool:
        self._record(f"scroll {dx},{dy}")
        if self.dry_run or not pyautogui:
            return True
        try:
            clicks = int(dy / 120) if abs(dy) >= 120 else (1 if dy > 0 else -1 if dy < 0 else 0)
            if clicks:
                pyautogui.scroll(clicks, _pause=False)
            return True
        except Exception as error:  # pragma: no cover
            self.last_error = str(error)
            return False

    def key_tap(self, key: str) -> bool:
        self._record(f"key {key}")
        if self.dry_run or not pyautogui:
            return True
        try:
            pyautogui.press(key)
            return True
        except Exception as error:  # pragma: no cover
            self.last_error = str(error)
            return False

    def key_combo(self, keys: list[str]) -> bool:
        self._record(f"combo {'+'.join(keys)}")
        if self.dry_run or not pyautogui:
            return True
        try:
            pyautogui.hotkey(*keys)
            return True
        except Exception as error:  # pragma: no cover
            self.last_error = str(error)
            return False

    def type_text(self, text: str) -> bool:
        self._record(f"type {len(text)} chars")
        if self.dry_run or not pyautogui:
            return True
        try:
            pyautogui.typewrite(text, interval=0.01)
            return True
        except Exception as error:  # pragma: no cover
            self.last_error = str(error)
            return False

    def media(self, command: str) -> bool:
        keys = {"playpause": "playpause", "next": "nexttrack", "prev": "prevtrack", "stop": "stop"}
        key = keys.get(command)
        if key and pyautogui and not self.dry_run:
            return self.key_tap(key)
        if SYSTEM == "Linux" and shutil.which("playerctl"):
            return _try(["playerctl", f"play-pause" if command == "playpause" else command])
        self._record(f"media {command}")
        return self.dry_run

    def volume(self, command: str, value: int | None = None) -> bool:
        self._record(f"volume {command} {value if value is not None else ''}".strip())
        if self.dry_run:
            return True
        if SYSTEM == "Linux":
            if shutil.which("pactl"):
                mapping = {"up": ["pactl", "set-sink-volume", "@DEFAULT_SINK@", "+5%"], "down": ["pactl", "set-sink-volume", "@DEFAULT_SINK@", "-5%"], "mute": ["pactl", "set-sink-mute", "@DEFAULT_SINK@", "toggle"]}
                if command in mapping:
                    return _try(mapping[command])
                if command == "set" and value is not None:
                    return _try(["pactl", "set-sink-volume", "@DEFAULT_SINK@", f"{int(value)}%"])
            if shutil.which("amixer"):
                key = {"up": "5%+", "down": "5%-", "mute": "toggle"}.get(command)
                if key:
                    return _try(["amixer", "-q", "set", "Master", key])
        if SYSTEM == "Darwin":
            if command == "mute":
                return _try(["osascript", "-e", "set volume output muted not (output muted of (get volume settings))"])
            delta = 6
            sign = "+" if command == "up" else "-"
            return _try(["osascript", "-e", f"set volume output volume (output volume of (get volume settings) {sign} {delta})"])
        if SYSTEM == "Windows" and pyautogui:
            return self.key_tap({"up": "volumeup", "down": "volumedown", "mute": "volumemute"}.get(command, "volumeup"))
        return False

    def brightness(self, command: str, value: int | None = None) -> bool:
        self._record(f"brightness {command}")
        if self.dry_run:
            return True
        if SYSTEM == "Linux":
            if shutil.which("brightnessctl"):
                if command == "set" and value is not None:
                    return _try(["brightnessctl", "set", f"{int(value)}%"])
                step = "10%+" if command == "up" else "10%-"
                return _try(["brightnessctl", "set", step])
            if shutil.which("xrandr") and command in {"up", "down"}:
                return _try(["xrandr", "--brightness", "1.0" if command == "up" else "0.6"])
        return False

    def screenshot(self, path: str | None = None) -> str | None:
        target = Path(path or f"camboard-shot-{int(time.time())}.png")
        if self.dry_run or ImageGrab is None:
            self._record(f"screenshot {target}")
            return None
        try:
            image = ImageGrab.grab()
            image.save(target)
            return str(target)
        except Exception as error:  # pragma: no cover
            self.last_error = str(error)
            return None

    def launch(self, app: str) -> bool:
        if not app:
            return False
        name = Path(app).name
        if name not in self.allowlist:
            self.last_error = f"{name} is not in the launch allowlist"
            return False
        self._record(f"launch {name}")
        if self.dry_run:
            return True
        try:
            subprocess.Popen([name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return True
        except OSError as error:
            self.last_error = str(error)
            return False

    def lock(self) -> bool:
        self._record("lock")
        if self.dry_run:
            return True
        if SYSTEM == "Linux":
            for command in (["loginctl", "lock-session"], ["xdg-screensaver", "lock"], ["gnome-screensaver-command", "-l"], ["dm-tool", "lock"]):
                if _try(command):
                    return True
        if SYSTEM == "Windows":
            return _try(["rundll32.exe", "user32.dll,LockWorkStation"])
        if SYSTEM == "Darwin":
            return _try(["pmset", "displaysleepnow"])
        return False

    def clipboard(self, text: str) -> bool:
        self._record(f"clipboard {len(text)}")
        if self.dry_run:
            return True
        if SYSTEM == "Linux":
            if shutil.which("xclip"):
                try:
                    subprocess.run(["xclip", "-selection", "clipboard"], input=text.encode(), check=False, timeout=4)
                    return True
                except (OSError, subprocess.SubprocessError):
                    return False
        if pyautogui:
            try:
                import pyperclip  # type: ignore
                pyperclip.copy(text)
                return True
            except Exception:
                return False
        return False

    def notify(self, title: str, body: str) -> bool:
        self._record(f"notify {title}")
        if self.dry_run:
            return True
        if SYSTEM == "Linux" and shutil.which("notify-send"):
            return _try(["notify-send", title, body])
        return False

    def screen_info(self) -> dict:
        width, height = self.screen_size()
        return {"width": width, "height": height, "platform": SYSTEM, "python": sys.version.split()[0], "pyautogui": bool(pyautogui), "dry_run": self.dry_run}

    def execute(self, action: str, args: dict[str, Any]) -> Any:
        handlers = {
            "pointer.move": lambda: self.move(float(args.get("x", 0)), float(args.get("y", 0))),
            "pointer.click": lambda: self.click(args.get("button", "left")),
            "pointer.doubleclick": lambda: self.double_click(),
            "pointer.down": lambda: self.pointer_down(args.get("button", "left")),
            "pointer.up": lambda: self.pointer_up(args.get("button", "left")),
            "pointer.scroll": lambda: self.scroll(int(args.get("dy", 0)), int(args.get("dx", 0))),
            "key.tap": lambda: self.key_tap(str(args.get("key", ""))),
            "key.combo": lambda: self.key_combo(list(args.get("keys", []))),
            "key.type": lambda: self.type_text(str(args.get("text", ""))),
            "media.playpause": lambda: self.media("playpause"),
            "media.next": lambda: self.media("next"),
            "media.prev": lambda: self.media("prev"),
            "media.stop": lambda: self.media("stop"),
            "volume.set": lambda: self.volume("set", int(args.get("value", 50))),
            "volume.up": lambda: self.volume("up"),
            "volume.down": lambda: self.volume("down"),
            "volume.mute": lambda: self.volume("mute"),
            "brightness.set": lambda: self.brightness("set", int(args.get("value", 70))),
            "brightness.up": lambda: self.brightness("up"),
            "brightness.down": lambda: self.brightness("down"),
            "screenshot": lambda: self.screenshot(args.get("path")),
            "launch": lambda: self.launch(str(args.get("app", ""))),
            "lock": lambda: self.lock(),
            "notify": lambda: self.notify(str(args.get("title", "CamBoard")), str(args.get("body", ""))),
            "clipboard.set": lambda: self.clipboard(str(args.get("text", ""))),
            "window.minimize": lambda: self.key_combo(["win", "down"]),
            "window.maximize": lambda: self.key_combo(["win", "up"]),
            "window.focus": lambda: self.key_combo(["alt", "tab"]),
            "present.start": lambda: self.key_tap("f5"),
            "present.end": lambda: self.key_tap("esc"),
            "present.next": lambda: self.key_tap("right"),
            "present.prev": lambda: self.key_tap("left"),
            "present.black": lambda: self.key_tap("b"),
            "screen.info": lambda: self.screen_info(),
            "ping": lambda: "pong",
        }
        handler = handlers.get(action)
        if handler is None:
            raise ValueError(f"Unknown control action: {action}")
        return handler()
