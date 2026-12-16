"""Marker gestures: dwell click, hold right-click, drag, edge scrolling."""

from __future__ import annotations

import time
from dataclasses import dataclass, field
from typing import Callable

from .geometry import clamp


@dataclass
class GestureEngine:
    dwell_ms: int = 900
    right_click_ms: int = 1800
    scroll_zone: float = 0.18
    scroll_speed: int = 220
    move_tolerance: float = 0.02
    cooldown_ms: int = 650
    enabled: bool = False
    phase: str = "idle"
    anchor: tuple[float, float] | None = None
    entered_at: float = 0.0
    last_click_at: float = 0.0
    last_scroll_at: float = 0.0
    drag_active: bool = False
    on_click: Callable[[float, float], None] | None = None
    on_right_click: Callable[[float, float], None] | None = None
    on_scroll: Callable[[int], None] | None = None
    on_drag_start: Callable[[float, float], None] | None = None
    on_drag_move: Callable[[float, float], None] | None = None
    on_drag_end: Callable[[], None] | None = None

    def reset(self) -> None:
        if self.drag_active and self.on_drag_end:
            self.on_drag_end()
        self.drag_active = False
        self.phase = "idle"
        self.anchor = None

    def _distance(self, a: tuple[float, float], b: tuple[float, float]) -> float:
        return ((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2) ** 0.5

    def update(self, point: tuple[float, float] | None, now: float | None = None) -> None:
        if not self.enabled:
            return
        now = now or time.time() * 1000.0
        if point is None:
            self.reset()
            return
        if self.phase == "scroll":
            if point[1] < self.scroll_zone and now - self.last_scroll_at > 120:
                self.last_scroll_at = now
                if self.on_scroll:
                    self.on_scroll(self.scroll_speed)
            elif point[1] > 1 - self.scroll_zone and now - self.last_scroll_at > 120:
                self.last_scroll_at = now
                if self.on_scroll:
                    self.on_scroll(-self.scroll_speed)
            return
        if self.phase in ("idle", "moved"):
            if self.anchor is None or self._distance(point, self.anchor) > self.move_tolerance:
                self.anchor = point
                self.entered_at = now
                if self.phase == "moved" and self.drag_active and self.on_drag_move:
                    self.on_drag_move(*point)
                else:
                    self.phase = "hovering"
            return
        if self.phase == "hovering":
            if self._distance(point, self.anchor) > self.move_tolerance:
                self.anchor = point
                self.entered_at = now
                return
            if now - self.entered_at >= self.right_click_ms and now - self.last_click_at > self.cooldown_ms:
                self.last_click_at = now
                self.phase = "moved"
                if self.on_right_click:
                    self.on_right_click(*point)
            elif now - self.entered_at >= self.dwell_ms and now - self.last_click_at > self.cooldown_ms:
                self.last_click_at = now
                self.phase = "moved"
                if self.on_click:
                    self.on_click(*point)

    @property
    def progress(self) -> float:
        if self.phase != "hovering":
            return 0.0
        return clamp((time.time() * 1000.0 - self.entered_at) / self.dwell_ms, 0, 1)

    def set_mode(self, mode: str) -> None:
        self.reset()
        self.phase = "scroll" if mode == "scroll" else "idle"
