"""Runtime settings for the CamBoard desktop agent."""

from __future__ import annotations

import json
from dataclasses import asdict, dataclass, field
from pathlib import Path


@dataclass
class Settings:
    camera: int = 0
    width: int = 1280
    height: int = 720
    fps: int = 60
    mirror: bool = True
    mode: str = "track"
    mouse: bool = False
    headless: bool = False
    threshold: float = 0.35
    min_blob: int = 4
    smoothing: float = 0.18
    latency_ms: float = 24.0
    precision: bool = True
    snap: bool = False
    grid_size: float = 0.05
    target: str = "red"
    ai: bool = True
    ai_order: list[str] = field(default_factory=lambda: ["nvidia", "ollama", "pollinations"])
    ollama_base: str = "http://127.0.0.1:11434"
    ollama_model: str = "llava"
    pollinations_base: str = "https://text.pollinations.ai"
    pollinations_model: str = "openai"
    nvidia_proxy: str = "https://camboard.chrif.net/web/api/nvidia.php"
    nvidia_model: str = "nvidia/nemotron-3.5-super-vl-120b-a12b"
    dwell_ms: int = 900
    right_click_ms: int = 1800
    scroll_zone: float = 0.18
    scroll_speed: int = 220
    dry_run: bool = False
    launch_allowlist: list[str] = field(default_factory=lambda: ["notepad", "calculator", "calc", "firefox", "chrome", "code", "vlc"])
    token: str = ""
    port: int = 8765
    http_port: int = 8080
    host: str = "0.0.0.0"
    serve: bool = False
    bridge_only: bool = False
    calibrate: bool = False
    record: str = ""
    calibration_path: str = "calibration.json"

    def save(self, path: Path | str) -> None:
        Path(path).write_text(json.dumps(asdict(self), indent=2))

    @classmethod
    def load(cls, path: Path | str) -> "Settings":
        path = Path(path)
        if not path.exists():
            return cls()
        data = json.loads(path.read_text())
        known = {f: data[f] for f in cls.__dataclass_fields__ if f in data}
        return cls(**known)
