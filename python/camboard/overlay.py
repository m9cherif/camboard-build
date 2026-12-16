"""HUD overlay drawing for the desktop preview window."""

from __future__ import annotations

from typing import Sequence

import cv2
import numpy as np

from .geometry import order_quad

INK = (60, 35, 23)
BLUE = (214, 87, 36)
MINT = (22, 204, 132)
WHITE = (255, 255, 255)


def draw_quad(frame: np.ndarray, quad: Sequence[Sequence[float]] | None, color=BLUE, dashed: bool = False) -> np.ndarray:
    if quad is None:
        return frame
    pts = np.asarray(order_quad(quad), dtype=np.int32)
    if dashed:
        for i in range(4):
            a, b = pts[i], pts[(i + 1) % 4]
            steps = 12
            for s in range(0, steps, 2):
                p1 = a + (b - a) * s / steps
                p2 = a + (b - a) * (s + 1) / steps
                cv2.line(frame, tuple(p1.astype(int)), tuple(p2.astype(int)), color, 2, cv2.LINE_AA)
    else:
        cv2.polylines(frame, [pts], True, color, 2, cv2.LINE_AA)
    for i, p in enumerate(pts):
        cv2.circle(frame, tuple(p), 6, color, -1, cv2.LINE_AA)
        cv2.putText(frame, str(i + 1), tuple(p + np.array([-4, 5])), cv2.FONT_HERSHEY_SIMPLEX, 0.5, WHITE, 1, cv2.LINE_AA)
    return frame


def draw_marker(frame: np.ndarray, point: tuple[int, int] | None, mapped: tuple[int, int] | None = None, confidence: float = 0.0) -> np.ndarray:
    if point is not None:
        cv2.circle(frame, point, 14, MINT, 2, cv2.LINE_AA)
        cv2.circle(frame, point, 3, MINT, -1, cv2.LINE_AA)
    if mapped is not None:
        cv2.circle(frame, mapped, 10, BLUE, 2, cv2.LINE_AA)
    return frame


def draw_hud(frame: np.ndarray, lines: Sequence[str], progress: float = 0.0) -> np.ndarray:
    height, width = frame.shape[:2]
    overlay = frame.copy()
    cv2.rectangle(overlay, (0, 0), (width, 34 + 18 * len(lines)), INK, -1)
    cv2.addWeighted(overlay, 0.55, frame, 0.45, 0, frame)
    for i, line in enumerate(lines):
        cv2.putText(frame, line, (16, 24 + i * 18), cv2.FONT_HERSHEY_SIMPLEX, 0.55, WHITE, 1, cv2.LINE_AA)
    if progress > 0:
        cx, cy = width // 2, height - 40
        cv2.circle(frame, (cx, cy), 22, (90, 90, 90), 3, cv2.LINE_AA)
        cv2.ellipse(frame, (cx, cy), (22, 22), -90, 0, int(360 * progress), MINT, 3, cv2.LINE_AA)
    return frame


def draw_help(frame: np.ndarray, lines: Sequence[str]) -> np.ndarray:
    height = frame.shape[0]
    for i, line in enumerate(lines):
        cv2.putText(frame, line, (16, height - 20 - (len(lines) - 1 - i) * 18), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (230, 230, 230), 1, cv2.LINE_AA)
    return frame
