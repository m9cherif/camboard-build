"""Keyless AI providers.

CamBoard never requires an API key. Board corners can be seeded by a local Ollama
vision model (default) and refined afterwards with classical vision, so precision does
not depend on the model. Pollinations provides a keyless text assistant for setup help.
"""

from __future__ import annotations

import base64
import json
import re
import urllib.error
import urllib.request
from dataclasses import dataclass
from typing import Sequence

import numpy as np

from .geometry import order_quad

try:
    import cv2
except ImportError:  # pragma: no cover
    cv2 = None


PROMPT = (
    "You are a precise computer-vision assistant. The image is a camera view of a projector screen or whiteboard. "
    "Locate the four outermost corners of the board surface (not the room, walls or table). "
    "Return ONLY minified JSON of the form {{\"corners\":[[x,y],[x,y],[x,y],[x,y]],\"confidence\":0-1}} "
    "where x,y are pixel coordinates in a {w}x{h} image. "
    "Order: top-left, top-right, bottom-right, bottom-left. "
    "If no board is visible return {{\"corners\":[],\"confidence\":0}}."
)


def _post_json(url: str, payload: dict, timeout: float = 60.0) -> dict:
    body = json.dumps(payload).encode("utf-8")
    request = urllib.request.Request(url, data=body, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.loads(response.read().decode("utf-8"))


def _get_json(url: str, timeout: float = 3.0) -> dict:
    with urllib.request.urlopen(url, timeout=timeout) as response:
        return json.loads(response.read().decode("utf-8"))


def parse_quad_json(text: str, width: int, height: int) -> tuple[list[list[float]], float] | None:
    if not text:
        return None
    cleaned = re.sub(r"```json|```", "", str(text), flags=re.IGNORECASE).strip()
    parsed = None
    try:
        parsed = json.loads(cleaned)
    except json.JSONDecodeError:
        match = re.search(r"\{.*\}", cleaned, re.DOTALL)
        if match:
            try:
                parsed = json.loads(match.group(0))
            except json.JSONDecodeError:
                parsed = None
        if parsed is None:
            match = re.search(r"\[.*\]", cleaned, re.DOTALL)
            if match:
                try:
                    parsed = {"corners": json.loads(match.group(0))}
                except json.JSONDecodeError:
                    return None
    if parsed is None:
        return None
    corners = parsed if isinstance(parsed, list) else parsed.get("corners") or parsed.get("points") or parsed.get("quad")
    if not isinstance(corners, list) or len(corners) != 4:
        return None
    pts = []
    for point in corners:
        if isinstance(point, (list, tuple)) and len(point) == 2:
            pts.append([float(point[0]), float(point[1])])
        elif isinstance(point, dict):
            pts.append([float(point.get("x", 0)), float(point.get("y", 0))])
        else:
            return None
    max_coord = max(max(p) for p in pts)
    normalized = max_coord <= 1.5
    scaled = [[x, y] if normalized else [x / width, y / height] for x, y in pts]
    scaled = [[min(max(x, 0.0), 1.0), min(max(y, 0.0), 1.0)] for x, y in scaled]
    quad = order_quad(scaled)
    confidence = float(parsed.get("confidence", 0.6)) if isinstance(parsed, dict) else 0.6
    if polygon_area(quad) < 0.04 or polygon_area(quad) > 0.995:
        return None
    return quad, confidence


def polygon_area(quad: Sequence[Sequence[float]]) -> float:  # local, scale-free
    pts = np.asarray(quad, dtype=float)
    x, y = pts[:, 0], pts[:, 1]
    return float(abs(np.dot(x, np.roll(y, -1)) - np.dot(y, np.roll(x, -1))) / 2.0)


def encode_png(frame: np.ndarray) -> str:
    if cv2 is None:  # pragma: no cover
        raise RuntimeError("OpenCV required to encode frames")
    ok, buffer = cv2.imencode(".png", frame)
    if not ok:
        raise RuntimeError("Failed to encode frame")
    return base64.b64encode(buffer.tobytes()).decode("ascii")


@dataclass
class AIResult:
    quad: list[list[float]] | None
    confidence: float = 0.0
    provider: str = "none"


class AIProvider:
    def __init__(self, ollama_base: str = "http://127.0.0.1:11434", ollama_model: str = "llava", pollinations_base: str = "https://text.pollinations.ai"):
        self.ollama_base = ollama_base.rstrip("/")
        self.ollama_model = ollama_model
        self.pollinations_base = pollinations_base.rstrip("/")

    def ollama_models(self) -> list[str]:
        try:
            data = _get_json(f"{self.ollama_base}/api/tags")
            return [m.get("name", "") for m in data.get("models", [])]
        except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError):
            return []

    def ollama_detect(self, frame: np.ndarray) -> AIResult:
        h, w = frame.shape[:2]
        models = self.ollama_models()
        if not models:
            return AIResult(None)
        model = self.ollama_model
        if model not in models and not any(m.startswith(model) for m in models):
            vision = next((m for m in models if re.search(r"llava|vision|moondream|minicpm|qwen.*vl|gemma3", m)), None)
            if vision is None:
                return AIResult(None)
            model = vision
        payload = {
            "model": model,
            "prompt": PROMPT.format(w=w, h=h),
            "images": [encode_png(frame)],
            "stream": False,
            "format": "json",
            "options": {"temperature": 0},
        }
        try:
            data = _post_json(f"{self.ollama_base}/api/generate", payload)
        except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError):
            return AIResult(None)
        parsed = parse_quad_json(data.get("response", ""), w, h)
        if not parsed:
            return AIResult(None)
        quad, confidence = parsed
        return AIResult([[x * w, y * h] for x, y in quad], confidence, f"ollama:{model}")

    def detect_board(self, frame: np.ndarray) -> dict | None:
        result = self.ollama_detect(frame)
        if result.quad is None:
            return None
        return {"quad": result.quad, "confidence": result.confidence, "provider": result.provider}

    def ask(self, prompt: str, system: str = "You are the CamBoard setup assistant. Answer briefly and practically.") -> dict:
        models = self.ollama_models()
        if models:
            model = self.ollama_model if self.ollama_model in models else models[0]
            try:
                data = _post_json(
                    f"{self.ollama_base}/api/chat",
                    {"model": model, "stream": False, "messages": [{"role": "system", "content": system}, {"role": "user", "content": prompt}]},
                )
                return {"text": data.get("message", {}).get("content", ""), "provider": f"ollama:{model}"}
            except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError):
                pass
        try:
            data = _post_json(
                f"{self.pollinations_base}/openai",
                {"model": "openai", "messages": [{"role": "system", "content": system}, {"role": "user", "content": prompt}]},
                timeout=30.0,
            )
            return {"text": data.get("choices", [{}])[0].get("message", {}).get("content", ""), "provider": "pollinations"}
        except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError, KeyError, IndexError) as error:
            return {"text": "", "provider": "none", "error": str(error)}
