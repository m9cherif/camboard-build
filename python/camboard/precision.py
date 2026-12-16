"""Shared precision utilities: One Euro smoothing, sub-pixel refinement, adaptive ROI gating,
temporal quad consensus, N-point homography fit, latency compensation and grid snapping."""

from __future__ import annotations

from collections import deque
from typing import Callable, Sequence

import numpy as np

from .geometry import clamp


class OneEuroFilter:
    """Low-latency adaptive low-pass filter (Casiez et al.)."""

    def __init__(self, min_cutoff: float = 0.9, beta: float = 0.035, d_cutoff: float = 1.0):
        self.min_cutoff = min_cutoff
        self.beta = beta
        self.d_cutoff = d_cutoff
        self.x: float | None = None
        self.prev_raw: float | None = None
        self.dx = 0.0
        self.t: float | None = None

    @staticmethod
    def alpha(cutoff: float, dt: float) -> float:
        tau = 1.0 / (2.0 * np.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)

    def reset(self) -> None:
        self.x = None
        self.prev_raw = None
        self.dx = 0.0
        self.t = None

    def filter(self, value: float, t: float) -> float:
        if self.x is None:
            self.x = float(value)
            self.prev_raw = float(value)
            self.t = t
            return self.x
        dt = max(1e-3, t - (self.t or t))
        self.t = t
        prev_raw = self.prev_raw if self.prev_raw is not None else value
        raw_dx = (value - prev_raw) / dt
        self.prev_raw = float(value)
        edx = self.dx + self.alpha(self.d_cutoff, dt) * (raw_dx - self.dx)
        self.dx = edx
        cutoff = self.min_cutoff + self.beta * abs(edx)
        a = self.alpha(cutoff, dt)
        self.x = self.x + a * (value - self.x)
        return self.x

    @property
    def velocity(self) -> float:
        return self.dx


class OneEuro2D:
    def __init__(self, min_cutoff: float = 0.9, beta: float = 0.035, d_cutoff: float = 1.0):
        self.fx = OneEuroFilter(min_cutoff, beta, d_cutoff)
        self.fy = OneEuroFilter(min_cutoff, beta, d_cutoff)

    def reset(self) -> None:
        self.fx.reset()
        self.fy.reset()

    def filter(self, x: float, y: float, t: float) -> tuple[float, float]:
        return self.fx.filter(x, t), self.fy.filter(y, t)

    @property
    def velocity(self) -> tuple[float, float]:
        return self.fx.velocity, self.fy.velocity


def refine_centroid(sample: Callable[[int, int], float], x0: float, y0: float, radius: int = 6, iterations: int = 2) -> tuple[float, float] | None:
    """Sub-pixel weighted centroid refinement in a local window."""
    x, y = float(x0), float(y0)
    for _ in range(iterations):
        cx, cy = int(round(x)), int(round(y))
        sw = sx = sy = 0.0
        for dy in range(-radius, radius + 1):
            for dx in range(-radius, radius + 1):
                w = sample(cx + dx, cy + dy)
                if not w:
                    continue
                sw += w
                sx += (cx + dx) * w
                sy += (cy + dy) * w
        if sw <= 1e-6:
            return None
        nx, ny = sx / sw, sy / sw
        moved = float(np.hypot(nx - x, ny - y))
        x, y = nx, ny
        if moved < 0.02:
            break
    return x, y


class AdaptiveGate:
    """Restricts marker detection to a predicted window that widens on misses."""

    def __init__(self, base: float = 0.14, grow: float = 0.02, max_radius: float = 0.45, max_miss: int = 6):
        self.base = base
        self.grow = grow
        self.max_radius = max_radius
        self.max_miss = max_miss
        self.point: tuple[float, float] | None = None
        self.vx = 0.0
        self.vy = 0.0
        self.misses = 0

    def reset(self) -> None:
        self.point = None
        self.vx = 0.0
        self.vy = 0.0
        self.misses = 0

    @property
    def lost(self) -> bool:
        return self.point is None or self.misses > self.max_miss

    def hit(self, x: float, y: float, dt: float = 1 / 30) -> None:
        if self.point is not None:
            alpha = 0.35
            dt = max(dt, 1e-3)
            self.vx = self.vx * (1 - alpha) + ((x - self.point[0]) / dt) * alpha
            self.vy = self.vy * (1 - alpha) + ((y - self.point[1]) / dt) * alpha
        self.point = (x, y)
        self.misses = 0

    def miss(self) -> None:
        self.misses += 1

    def predict(self, dt: float = 1 / 30) -> tuple[float, float] | None:
        if self.point is None:
            return None
        return self.point[0] + self.vx * dt, self.point[1] + self.vy * dt

    def roi(self, width: int, height: int) -> tuple[int, int, int, int] | None:
        predicted = self.predict()
        if self.lost or predicted is None:
            return None
        speed = float(np.hypot(self.vx, self.vy))
        half = clamp(self.base + self.misses * self.grow + speed * 0.08, self.base, self.max_radius)
        x0 = int(clamp(round((predicted[0] - half) * width), 0, width - 1))
        y0 = int(clamp(round((predicted[1] - half) * height), 0, height - 1))
        x1 = int(clamp(round((predicted[0] + half) * width), 1, width))
        y1 = int(clamp(round((predicted[1] + half) * height), 1, height))
        return x0, y0, x1, y1


class QuadConsensus:
    """Median consensus over the most recent board quads with spread reporting."""

    def __init__(self, size: int = 5):
        self.size = size
        self.frames: deque[list[list[float]]] = deque(maxlen=size)

    def reset(self) -> None:
        self.frames.clear()

    @property
    def count(self) -> int:
        return len(self.frames)

    def push(self, corners: Sequence[Sequence[float]]) -> dict | None:
        if corners is None or len(corners) != 4:
            return None
        self.frames.append([[float(p[0]), float(p[1])] for p in corners])
        return self.get()

    def get(self) -> dict | None:
        if not self.frames:
            return None
        arr = np.asarray(list(self.frames), dtype=float)
        median = np.median(arr, axis=0)
        spread = float(np.max(np.hypot(arr[..., 0] - median[..., 0], arr[..., 1] - median[..., 1])))
        return {"corners": [[float(x), float(y)] for x, y in median], "spread": spread, "count": len(self.frames)}


def fit_homography_n(src: Sequence[Sequence[float]], dst: Sequence[Sequence[float]]) -> np.ndarray | None:
    """Least-squares homography (3x3) from N >= 4 correspondences (normalized DLT/LSQ)."""
    if src is None or dst is None or len(src) < 4 or len(src) != len(dst):
        return None
    src_arr = np.asarray(src, dtype=float)
    dst_arr = np.asarray(dst, dtype=float)
    rows = []
    for (x, y), (u, v) in zip(src_arr, dst_arr):
        rows.append([x, y, 1, 0, 0, 0, -u * x, -u * y, -u])
        rows.append([0, 0, 0, x, y, 1, -v * x, -v * y, -v])
    a = np.asarray(rows, dtype=float)
    _, _, vt = np.linalg.svd(a)
    h = vt[-1]
    if abs(h[8]) < 1e-12:
        return None
    h = (h / h[8]).reshape(3, 3)
    return h


def project_homography(h: np.ndarray, x: float, y: float) -> tuple[float, float]:
    p = h @ np.array([x, y, 1.0])
    if abs(p[2]) < 1e-9:
        return float(p[0]), float(p[1])
    return float(p[0] / p[2]), float(p[1] / p[2])


def predict_point(x: float, y: float, vx: float, vy: float, latency_ms: float = 0.0) -> tuple[float, float]:
    if not latency_ms:
        return x, y
    dt = latency_ms / 1000.0
    return x + vx * dt, y + vy * dt


def snap_point(x: float, y: float, grid: float = 0.05) -> tuple[float, float]:
    if not grid or grid <= 0:
        return x, y
    return clamp(round(x / grid) * grid, 0.0, 1.0), clamp(round(y / grid) * grid, 0.0, 1.0)
