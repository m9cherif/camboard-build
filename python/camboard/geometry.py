"""Scale-free geometry helpers shared by the detector, tracker and calibration."""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from typing import Iterable, Sequence

import numpy as np

EPS = 1e-9
Point = Sequence[float]


def clamp(value: float, low: float, high: float) -> float:
    return low if value < low else high if value > high else value


def quad_area(quad: Sequence[Point]) -> float:
    pts = np.asarray(quad, dtype=float)
    x = pts[:, 0]
    y = pts[:, 1]
    return float(abs(np.dot(x, np.roll(y, -1)) - np.dot(y, np.roll(x, -1))) / 2.0)


def quad_centroid(quad: Sequence[Point]) -> tuple[float, float]:
    pts = np.asarray(quad, dtype=float)
    cx = float(np.mean(pts[:, 0]))
    cy = float(np.mean(pts[:, 1]))
    return cx, cy


def order_quad(points: Iterable[Point]) -> list[list[float]]:
    pts = [[float(p[0]), float(p[1])] for p in points]
    if len(pts) != 4:
        raise ValueError("order_quad expects exactly four points")
    sums = [p[0] + p[1] for p in pts]
    diffs = [p[0] - p[1] for p in pts]
    tl = pts[int(np.argmin(sums))]
    br = pts[int(np.argmax(sums))]
    tr = pts[int(np.argmax(diffs))]
    bl = pts[int(np.argmin(diffs))]
    return [tl, tr, br, bl]


def is_convex(quad: Sequence[Point]) -> bool:
    pts = np.asarray(quad, dtype=float)
    n = len(pts)
    if n < 3:
        return False
    signs = []
    for i in range(n):
        a, b, c = pts[i], pts[(i + 1) % n], pts[(i + 2) % n]
        cross = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0])
        if abs(cross) < EPS:
            continue
        signs.append(1 if cross > 0 else -1)
    return len(set(signs)) <= 1 and bool(signs)


def point_in_quad(quad: Sequence[Point], x: float, y: float) -> bool:
    pts = np.asarray(quad, dtype=float)
    inside = False
    n = len(pts)
    j = n - 1
    for i in range(n):
        xi, yi = pts[i]
        xj, yj = pts[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi + EPS) + xi:
            inside = not inside
        j = i
    return inside


def homography_from_quads(src: Sequence[Point], dst: Sequence[Point]) -> np.ndarray:
    a = []
    b = []
    for (x, y), (u, v) in zip(src, dst):
        a.append([x, y, 1, 0, 0, 0, -u * x, -u * y])
        a.append([0, 0, 0, x, y, 1, -v * x, -v * y])
        b.append(u)
        b.append(v)
    h = np.linalg.solve(np.asarray(a, dtype=float), np.asarray(b, dtype=float))
    return np.append(h, 1.0).reshape(3, 3)


def apply_homography(h: np.ndarray, x: float, y: float) -> tuple[float, float]:
    vec = h @ np.array([x, y, 1.0])
    if abs(vec[2]) < EPS:
        return float(x), float(y)
    return float(vec[0] / vec[2]), float(vec[1] / vec[2])


def invert_homography(h: np.ndarray) -> np.ndarray:
    return np.linalg.inv(h)


def square_homography(quad: Sequence[Point]) -> np.ndarray:
    return homography_from_quads(order_quad(quad), [(0, 0), (1, 0), (1, 1), (0, 1)])


def quad_quality(quad: Sequence[Point]) -> dict:
    q = order_quad(quad)
    tl, tr, br, bl = (np.asarray(p, dtype=float) for p in q)
    width = (np.linalg.norm(tr - tl) + np.linalg.norm(br - bl)) / 2.0
    height = (np.linalg.norm(bl - tl) + np.linalg.norm(br - tr)) / 2.0
    if width < 1e-6 or height < 1e-6:
        return {"score": 0.0, "aspect": 0.0, "rectangularity": 0.0, "convex": False}
    angle = lambda a, b, c: math.degrees(
        math.acos(clamp(float(np.dot(a - b, c - b)) / (np.linalg.norm(a - b) * np.linalg.norm(c - b) + EPS), -1, 1))
    )
    angles = [angle(tl, tr, br), angle(tr, br, bl), angle(br, bl, tl), angle(bl, tl, tr)]
    rectangularity = 1 - sum(abs(a - 90) for a in angles) / (4 * 45)
    aspect = max(width, height) / max(min(width, height), 1e-6)
    convex = is_convex(q)
    score = (
        clamp(rectangularity, 0, 1) * 0.6
        + (0.2 if convex else 0.0)
        + clamp(1 - abs(aspect - 1.55) / 1.6, 0, 1) * 0.2
    )
    return {"score": float(score), "aspect": float(aspect), "rectangularity": float(rectangularity), "convex": convex}


@dataclass
class KalmanFilter:
    """Constant-velocity 2D smoothing filter for normalized coordinates."""

    process_noise: float = 0.012
    measurement_noise: float = 0.08
    velocity_damper: float = 0.86
    _x: np.ndarray | None = field(default=None, init=False, repr=False)

    def reset(self) -> None:
        self._x = None

    def predict(self, dt: float = 1.0 / 30) -> np.ndarray | None:
        if self._x is None:
            return None
        px, py, vx, vy = self._x
        nvx = vx * self.velocity_damper
        nvy = vy * self.velocity_damper
        self._x = np.array([px + nvx * dt * 60, py + nvy * dt * 60, nvx, nvy])
        return self._x[:2].copy()

    def update(self, z: Sequence[float], dt: float = 1.0 / 30) -> np.ndarray:
        z = np.asarray(z, dtype=float)
        if self._x is None:
            self._x = np.array([z[0], z[1], 0.0, 0.0])
            return self._x[:2].copy()
        self.predict(dt)
        gain = clamp(self.measurement_noise / (self.measurement_noise + self.process_noise), 0.02, 0.95)
        px, py = self._x[0], self._x[1]
        nx = px + gain * (z[0] - px)
        ny = py + gain * (z[1] - py)
        vx = (nx - px) / max(dt, 1e-3) / 60
        vy = (ny - py) / max(dt, 1e-3) / 60
        self._x = np.array([nx, ny, vx, vy])
        return self._x[:2].copy()

    @property
    def position(self) -> tuple[float, float] | None:
        return None if self._x is None else (float(self._x[0]), float(self._x[1]))

    @property
    def velocity(self) -> tuple[float, float]:
        return (0.0, 0.0) if self._x is None else (float(self._x[2]), float(self._x[3]))
