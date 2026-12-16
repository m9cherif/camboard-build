"""Persist and apply the four-point homography between camera and board space."""

from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Sequence

import numpy as np

from .geometry import (
    apply_homography,
    homography_from_quads,
    invert_homography,
    order_quad,
    point_in_quad,
    quad_quality,
)

DEFAULT_PATH = Path("calibration.json")


class Calibration:
    def __init__(self, corners: Sequence[Sequence[float]] | None = None, source: str | None = None, score: float = 0.0):
        self.corners: list[list[float]] | None = None
        self.homography: np.ndarray | None = None
        self.inverse: np.ndarray | None = None
        self.source = source
        self.score = score
        self.saved_at: float | None = None
        if corners is not None:
            self.set_from_camera_quad(corners, source or "manual", score)

    @classmethod
    def load(cls, path: Path | str = DEFAULT_PATH) -> "Calibration":
        path = Path(path)
        if not path.exists():
            return cls()
        try:
            data = json.loads(path.read_text())
        except (json.JSONDecodeError, OSError):
            return cls()
        corners = data.get("corners")
        return cls(corners, data.get("source"), float(data.get("score", 0.0))) if corners else cls()

    def set_from_camera_quad(self, quad: Sequence[Sequence[float]], source: str = "manual", score: float = 0.0) -> "Calibration":
        ordered = order_quad(quad)
        self.corners = ordered
        self.homography = homography_from_quads(ordered, [(0, 0), (1, 0), (1, 1), (0, 1)])
        self.inverse = invert_homography(self.homography)
        self.source = source
        self.score = score
        self.saved_at = time.time()
        return self

    def validate(self) -> dict:
        if self.homography is None or self.corners is None:
            return {"ok": False, "reason": "no calibration"}
        quality = quad_quality(self.corners)
        ok = quality["score"] > 0.5
        return {"ok": ok, "reason": "ok" if ok else "degenerate quad", "quality": quality}

    def project(self, x: float, y: float) -> tuple[float, float]:
        if self.homography is None:
            return float(x), float(y)
        return apply_homography(self.homography, x, y)

    def unproject(self, x: float, y: float) -> tuple[float, float]:
        if self.inverse is None:
            return float(x), float(y)
        return apply_homography(self.inverse, x, y)

    def is_inside_board(self, x: float, y: float) -> bool:
        if self.corners is None:
            return 0.0 <= x <= 1.0 and 0.0 <= y <= 1.0
        return point_in_quad(self.corners, x, y)

    def save(self, path: Path | str = DEFAULT_PATH) -> None:
        Path(path).write_text(self.to_json())

    def to_json(self) -> str:
        return json.dumps(
            {
                "type": "camboard.calibration",
                "version": 2,
                "corners": self.corners,
                "homography": self.homography.tolist() if self.homography is not None else None,
                "source": self.source,
                "score": self.score,
                "saved_at": self.saved_at,
            },
            indent=2,
        )

    def import_json(self, text: str) -> dict:
        data = json.loads(text)
        corners = data.get("corners")
        if corners:
            self.set_from_camera_quad(corners, data.get("source", "imported"), float(data.get("score", 0.0)))
        elif data.get("homography"):
            self.homography = np.asarray(data["homography"], dtype=float).reshape(3, 3)
            self.inverse = invert_homography(self.homography)
            self.source = data.get("source", "imported")
        return self.validate()
