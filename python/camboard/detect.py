"""AI-assisted board (projected surface) detection with local sub-pixel refinement."""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from typing import Sequence

import numpy as np

from .geometry import order_quad, point_in_quad, quad_area, quad_quality

try:  # pragma: no cover - OpenCV is an optional but recommended dependency
    import cv2
except ImportError:  # pragma: no cover
    cv2 = None


@dataclass
class Detection:
    found: bool
    quad: list[list[float]] | None = None
    score: float = 0.0
    source: str = "builtin"
    quality: dict = field(default_factory=dict)
    candidates: list[dict] = field(default_factory=list)


def _quad_from_contour(contour: np.ndarray, frame_area: float, image_shape: Sequence[int]) -> list[list[float]] | None:
    hull = cv2.convexHull(contour)
    peri = cv2.arcLength(hull, True)
    for epsilon in (0.02, 0.03, 0.05, 0.08):
        approx = cv2.approxPolyDP(hull, epsilon * peri, True)
        if len(approx) == 4:
            return [list(map(float, p[0])) for p in approx]
    rect = cv2.minAreaRect(contour)
    box = cv2.boxPoints(rect)
    if quad_area(box) / max(frame_area, 1) < 0.05:
        return None
    return [list(map(float, p)) for p in box]


def _score_quad(quad: Sequence[Sequence[float]], gray: np.ndarray, edges: np.ndarray) -> float:
    h, w = gray.shape[:2]
    area_frac = quad_area(quad) / float(w * h)
    if area_frac < 0.05 or area_frac > 0.985:
        return 0.0
    quality = quad_quality(quad)
    q = order_quad(quad)
    step = max(1, min(w, h) // 60)
    ys, xs = np.mgrid[0:h:step, 0:w:step]
    inside_samples = []
    outside_samples = []
    for x, y in zip(xs.ravel(), ys.ravel()):
        value = float(gray[y, x])
        (inside_samples if point_in_quad(q, float(x), float(y)) else outside_samples).append(value)
    inside = float(np.mean(inside_samples)) if inside_samples else 0.0
    outside = float(np.mean(outside_samples)) if outside_samples else 0.0
    contrast = float(np.clip((inside - outside) / 60.0, 0, 1))
    edge_hits = []
    for i, p in enumerate(q):
        n = q[(i + 1) % 4]
        samples = 40
        hits = 0
        for s in range(samples + 1):
            x = int(round(p[0] + (n[0] - p[0]) * s / samples))
            y = int(round(p[1] + (n[1] - p[1]) * s / samples))
            x0, x1 = max(0, x - 1), min(w, x + 2)
            y0, y1 = max(0, y - 1), min(h, y + 2)
            if edges[y0:y1, x0:x1].max(initial=0) > 0:
                hits += 1
        edge_hits.append(hits / (samples + 1))
    edge_score = float(np.mean(edge_hits))
    area_score = float(np.clip(1 - abs(area_frac - 0.45) / 0.5, 0, 1))
    rectangular_bonus = float(np.clip((quality["rectangularity"] - 0.6) / 0.4, 0, 1))
    return edge_score * 0.34 + quality["score"] * 0.24 + contrast * 0.16 + area_score * 0.16 + rectangular_bonus * 0.10


def _refine_corners(quad: Sequence[Sequence[float]], gray: np.ndarray) -> list[list[float]]:
    pts = np.asarray(quad, dtype=np.float32).reshape(-1, 1, 2)
    criteria = (cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER, 40, 0.05)
    refined = cv2.cornerSubPix(gray, pts.copy(), (9, 9), (-1, -1), criteria)
    return [list(map(float, p[0])) for p in refined]


class BoardDetector:
    def __init__(self, max_dim: int = 640, ai=None):
        self.max_dim = max_dim
        self.ai = ai

    def candidate_quads(self, frame: np.ndarray) -> list[dict]:
        h, w = frame.shape[:2]
        scale = min(1.0, self.max_dim / max(w, h))
        small = cv2.resize(frame, (int(w * scale), int(h * scale))) if scale < 1 else frame
        gray = cv2.cvtColor(small, cv2.COLOR_BGR2GRAY)
        gray = cv2.GaussianBlur(gray, (5, 5), 0)
        edges = cv2.Canny(gray, 40, 120)
        kernel = cv2.getStructuringElement(cv2.MORPH_RECT, (5, 5))
        edges_d = cv2.dilate(edges, kernel, iterations=1)
        frame_area = float(small.shape[0] * small.shape[1])
        candidates: list[dict] = []

        _, bright = cv2.threshold(gray, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
        bright = cv2.morphologyEx(bright, cv2.MORPH_CLOSE, kernel, iterations=2)
        contours, _ = cv2.findContours(bright, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        for contour in sorted(contours, key=cv2.contourArea, reverse=True)[:6]:
            if cv2.contourArea(contour) < frame_area * 0.03:
                continue
            quad = _quad_from_contour(contour, frame_area, small.shape)
            if quad:
                candidates.append({"quad_small": quad, "source": "bright"})

        lines = cv2.HoughLinesP(edges_d, 1, math.pi / 180, threshold=60, minLineLength=int(min(small.shape) * 0.3), maxLineGap=20)
        if lines is not None:
            vertical, horizontal = [], []
            for x1, y1, x2, y2 in np.asarray(lines).reshape(-1, 4):
                angle = math.degrees(math.atan2(y2 - y1, x2 - x1)) % 180
                (vertical if 60 <= angle <= 120 else horizontal).append((float(x1), float(y1), float(x2), float(y2)))
            if len(vertical) >= 2 and len(horizontal) >= 2:
                left, right = vertical[0], vertical[-1]
                top, bottom = horizontal[0], horizontal[-1]
                quad = []
                for line_a, line_b in ((top, left), (top, right), (bottom, right), (bottom, left)):
                    px, py, qx, qy = line_a
                    rx, ry, sx, sy = line_b
                    denom = (px - qx) * (ry - sy) - (py - qy) * (rx - sx)
                    if abs(denom) < 1e-9:
                        break
                    t = ((px - rx) * (ry - sy) - (py - ry) * (rx - sx)) / denom
                    quad.append([px + t * (qx - px), py + t * (qy - py)])
                if len(quad) == 4 and quad_quality(quad)["convex"]:
                    candidates.append({"quad_small": quad, "source": "hough"})

        scored = []
        for candidate in candidates:
            quad = np.asarray(candidate["quad_small"], dtype=float) / scale
            quad = [list(map(float, p)) for p in quad]
            score = _score_quad(quad, gray, edges_d)
            if score > 0:
                scored.append({"quad": order_quad(quad), "score": float(score), "source": candidate["source"], "quality": quad_quality(quad)})
        scored.sort(key=lambda c: c["score"], reverse=True)
        return scored

    def detect(self, frame: np.ndarray) -> Detection:
        if cv2 is None:  # pragma: no cover
            raise RuntimeError("OpenCV is required for board detection; install opencv-python")
        candidates: list[dict] = []
        source = "builtin"
        if self.ai is not None:
            seeded = self.ai.detect_board(frame)
            if seeded is not None and seeded.get("quad"):
                candidates.append({"quad": seeded["quad"], "score": float(seeded.get("confidence", 0.5)), "source": seeded.get("provider", "ai"), "quality": quad_quality(seeded["quad"])})
                source = seeded.get("provider", "ai")
        candidates.extend(self.candidate_quads(frame))
        if not candidates:
            return Detection(found=False, source=source)
        h, w = frame.shape[:2]
        gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
        best = None
        for candidate in candidates:
            quad = np.asarray(candidate["quad"], dtype=float)
            quad[:, 0] = np.clip(quad[:, 0], 0, w - 1)
            quad[:, 1] = np.clip(quad[:, 1], 0, h - 1)
            refined = _refine_corners(quad, gray)
            quality = quad_quality(refined)
            score = candidate["score"] * 0.65 + quality["score"] * 0.35
            entry = {"quad": refined, "score": score, "source": candidate["source"], "quality": quality}
            if best is None or score > best["score"]:
                best = entry
        if best is None or best["score"] <= 0:
            return Detection(found=False, source=source)
        return Detection(
            found=True,
            quad=order_quad(best["quad"]),
            score=float(best["score"]),
            source=best["source"],
            quality=best["quality"],
            candidates=candidates[:3],
        )
