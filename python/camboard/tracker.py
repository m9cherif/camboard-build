"""Precise marker tracking: adaptive HSV back-projection, sub-pixel centroid, Kalman smoothing."""

from __future__ import annotations

import time
from collections import deque
from typing import Sequence

import numpy as np

from .geometry import KalmanFilter, clamp
from .precision import AdaptiveGate, OneEuro2D, refine_centroid

PRESETS: dict[str, dict] = {
    "red": {"h": 0.0, "hue_tol": 22.0, "sat_min": 0.32, "val_min": 0.28},
    "orange": {"h": 28.0, "hue_tol": 18.0, "sat_min": 0.40, "val_min": 0.30},
    "yellow": {"h": 55.0, "hue_tol": 18.0, "sat_min": 0.42, "val_min": 0.42},
    "green": {"h": 120.0, "hue_tol": 40.0, "sat_min": 0.30, "val_min": 0.25},
    "blue": {"h": 220.0, "hue_tol": 38.0, "sat_min": 0.32, "val_min": 0.25},
    "magenta": {"h": 315.0, "hue_tol": 26.0, "sat_min": 0.32, "val_min": 0.25},
}


def rgb_to_hsv(image: np.ndarray) -> np.ndarray:
    """Vectorized RGB (uint8 or float) to HSV with H in degrees [0,360), S,V in [0,1]."""
    arr = image.astype(np.float32) / 255.0
    r, g, b = arr[..., 0], arr[..., 1], arr[..., 2]
    mx = np.max(arr, axis=-1)
    mn = np.min(arr, axis=-1)
    diff = mx - mn
    h = np.zeros_like(mx)
    mask = diff > 1e-6
    rmask = mask & (mx == r)
    gmask = mask & (mx == g)
    bmask = mask & (mx == b)
    h[rmask] = ((g[rmask] - b[rmask]) / diff[rmask]) % 6
    h[gmask] = (b[gmask] - r[gmask]) / diff[gmask] + 2
    h[bmask] = (r[bmask] - g[bmask]) / diff[bmask] + 4
    h *= 60.0
    sat = np.where(mx < 1e-6, 0.0, diff / np.maximum(mx, 1e-6))
    return np.stack([h, sat, mx], axis=-1)


def hue_distance(a: np.ndarray | float, b: float) -> np.ndarray | float:
    d = np.abs(a - b) % 360.0
    return np.minimum(d, 360.0 - d)


def matches_hsv(hsv: np.ndarray, target: dict) -> np.ndarray:
    h, s, v = hsv[..., 0], hsv[..., 1], hsv[..., 2]
    dh = hue_distance(h, target["h"])
    weight = (
        (1 - dh / max(target["hue_tol"], 1e-6))
        * np.clip((s - target["sat_min"]) / 0.4, 0, 1)
        * np.clip((v - target["val_min"]) / 0.4, 0, 1)
    )
    return np.where(
        (v >= target["val_min"]) & (s >= target["sat_min"]) & (dh <= target["hue_tol"]),
        weight,
        0.0,
    )


def learn_target(image: np.ndarray, cx: int, cy: int, radius: int = 6) -> dict | None:
    h, w = image.shape[:2]
    x0, x1 = max(0, cx - radius), min(w, cx + radius + 1)
    y0, y1 = max(0, cy - radius), min(h, cy + radius + 1)
    patch = image[y0:y1, x0:x1]
    if patch.size == 0:
        return None
    hsv = rgb_to_hsv(patch).reshape(-1, 3)
    hsv = hsv[(hsv[:, 1] > 0.2) & (hsv[:, 2] > 0.2)]
    if len(hsv) == 0:
        return None
    mean_h = float(np.degrees(np.arctan2(np.mean(np.sin(np.radians(hsv[:, 0]))), np.mean(np.cos(np.radians(hsv[:, 0]))))) % 360)
    spread = float(np.max(hue_distance(hsv[:, 0], mean_h)))
    return {
        "name": "custom",
        "h": mean_h,
        "hue_tol": float(clamp(spread * 1.7 + 12, 14, 55)),
        "sat_min": float(clamp(np.mean(hsv[:, 1]) * 0.42, 0.12, 0.72)),
        "val_min": float(clamp(np.mean(hsv[:, 2]) * 0.32, 0.10, 0.70)),
    }


def _label(mask: np.ndarray) -> tuple[np.ndarray, list[tuple[int, list[tuple[int, int]]]]]:
    h, w = mask.shape
    labels = np.full((h, w), -1, dtype=np.int32)
    components: list[tuple[int, list[tuple[int, int]]]] = []
    label = 0
    for sy in range(h):
        for sx in range(w):
            if not mask[sy, sx] or labels[sy, sx] != -1:
                continue
            queue = deque([(sx, sy)])
            labels[sy, sx] = label
            pixels: list[tuple[int, int]] = []
            while queue:
                x, y = queue.popleft()
                pixels.append((x, y))
                for dy in (-1, 0, 1):
                    for dx in (-1, 0, 1):
                        nx, ny = x + dx, y + dy
                        if 0 <= nx < w and 0 <= ny < h and mask[ny, nx] and labels[ny, nx] == -1:
                            labels[ny, nx] = label
                            queue.append((nx, ny))
            components.append((label, pixels))
            label += 1
    return labels, components


class MarkerTracker:
    def __init__(self, target: dict | str | None = "red", min_blob: int = 4, max_dim: int = 320, max_blob_fraction: float = 0.25):
        self.target = PRESETS[target] if isinstance(target, str) and target in PRESETS else target or PRESETS["red"]
        self.min_blob = min_blob
        self.max_dim = max_dim
        self.max_blob_fraction = max_blob_fraction
        self.kalman = KalmanFilter()
        self.filter = OneEuro2D()
        self.gate = AdaptiveGate()
        self.last_detect_at = 0.0
        self.last_seen: tuple[float, float] | None = None
        self.confidence = 0.0
        self.lost_frames = 0

    def reset(self) -> None:
        self.kalman.reset()
        self.filter.reset()
        self.gate.reset()
        self.last_detect_at = 0.0
        self.last_seen = None
        self.confidence = 0.0
        self.lost_frames = 0

    def _refine(self, image: np.ndarray, x: float, y: float, radius: int = 6) -> tuple[float, float]:
        h, w = image.shape[:2]
        cx, cy = int(round(x)), int(round(y))
        x0, x1 = max(0, cx - radius), min(w, cx + radius + 1)
        y0, y1 = max(0, cy - radius), min(h, cy + radius + 1)
        patch = image[y0:y1, x0:x1]
        if patch.size == 0:
            return x, y
        weights = matches_hsv(rgb_to_hsv(patch), self.target)

        def sample(px: int, py: int) -> float:
            ix, iy = px - x0, py - y0
            if 0 <= ix < weights.shape[1] and 0 <= iy < weights.shape[0]:
                return float(weights[iy, ix])
            return 0.0

        refined = refine_centroid(sample, x, y, radius, 2)
        return refined or (x, y)

    def detect(self, image: np.ndarray, roi: tuple[int, int, int, int] | None = None) -> dict | None:
        h, w = image.shape[:2]
        scale = min(1.0, self.max_dim / max(w, h))
        if scale < 1.0:
            step = max(1, int(1 / scale))
            small = image[::step, ::step]
            sx, sy = w / small.shape[1], h / small.shape[0]
        else:
            small = image
            sx = sy = 1.0
        sh, sw = small.shape[:2]
        weight = matches_hsv(rgb_to_hsv(small), self.target)
        if roi is None and self.gate.point is not None and not self.gate.lost:
            roi = self.gate.roi(w, h)
        if roi is not None:
            rx0 = int(clamp(roi[0] / sx, 0, sw - 1))
            ry0 = int(clamp(roi[1] / sy, 0, sh - 1))
            rx1 = int(clamp(roi[2] / sx, 1, sw))
            ry1 = int(clamp(roi[3] / sy, 1, sh))
            gate_mask = np.zeros_like(weight, dtype=bool)
            gate_mask[ry0:ry1, rx0:rx1] = True
            weight = np.where(gate_mask, weight, 0.0)
        mask = weight > 0
        if mask.sum() < self.min_blob:
            self.lost_frames += 1
            self.gate.miss()
            self.confidence *= 0.6
            return None
        labels, components = _label(mask)
        blobs = []
        for label, pixels in components:
            if len(pixels) < self.min_blob or len(pixels) > sw * sh * self.max_blob_fraction:
                continue
            xs = np.array([p[0] for p in pixels], dtype=float)
            ys = np.array([p[1] for p in pixels], dtype=float)
            weights = np.array([weight[p[1], p[0]] or 0.5 for p in pixels], dtype=float)
            cx = float(np.sum(xs * weights) / np.sum(weights)) * sx
            cy = float(np.sum(ys * weights) / np.sum(weights)) * sy
            bw, bh = float(np.ptp(xs)) + 1, float(np.ptp(ys)) + 1
            fill = len(pixels) / max(bw * bh, 1)
            aspect = max(bw, bh) / max(min(bw, bh), 1)
            circularity = clamp(fill / clamp(aspect, 1, 2.2), 0, 1)
            proximity = 1.0
            if self.last_seen is not None:
                proximity = clamp(1 - float(np.hypot(cx - self.last_seen[0], cy - self.last_seen[1])) / (w * 0.5), 0, 1)
            score = clamp(len(pixels) / 90, 0, 1) * 0.5 + circularity * 0.3 + proximity * 0.2
            blobs.append({"x": cx, "y": cy, "size": len(pixels), "score": score, "fill": fill, "aspect": aspect, "circularity": circularity})
        if not blobs:
            self.lost_frames += 1
            self.gate.miss()
            self.confidence *= 0.6
            return None
        blobs.sort(key=lambda b: b["score"], reverse=True)
        best = blobs[0]
        best["x"], best["y"] = self._refine(image, best["x"], best["y"])
        now = time.monotonic()
        dt = float(clamp(now - self.last_detect_at, 1 / 240, 0.5)) if self.last_detect_at else 1 / 30
        self.last_detect_at = now
        self.lost_frames = 0
        self.confidence = float(best["score"])
        self.last_seen = (best["x"], best["y"])
        self.gate.hit(best["x"] / w, best["y"] / h, dt)
        fx, fy = self.filter.filter(best["x"] / w, best["y"] / h, now)
        fx *= w
        fy *= h
        smoothed = self.kalman.update([best["x"], best["y"]], dt)
        return {
            "raw": [best["x"], best["y"]],
            "x": float(fx),
            "y": float(fy),
            "smoothed": [float(smoothed[0]), float(smoothed[1])],
            "velocity": [self.filter.velocity[0] * w, self.filter.velocity[1] * h],
            "confidence": self.confidence,
            "size": best["size"],
            "dt": dt,
            "blob": best,
            "alternatives": blobs[1:4],
        }


def pick_preset(name: str) -> dict:
    if name in PRESETS:
        return dict(PRESETS[name])
    return dict(PRESETS["red"])
