import { clamp, dist } from './geometry.js?v=0.4.18';

export class GestureEngine extends EventTarget {
  constructor(options = {}) {
    super();
    this.dwellMs = options.dwellMs ?? 900;
    this.rightClickMs = options.rightClickMs ?? 1800;
    this.scrollZone = options.scrollZone ?? 0.18;
    this.scrollSpeed = options.scrollSpeed ?? 220;
    this.moveTolerance = options.moveTolerance ?? 0.02;
    this.dragThreshold = options.dragThreshold ?? 0.03;
    this.cooldownMs = options.cooldownMs ?? 650;
    this.enabled = false;
    this.phase = 'idle';
    this.anchor = null;
    this.enteredAt = 0;
    this.lastClickAt = 0;
    this.dragActive = false;
    this.lastScrollAt = 0;
    this.trail = [];
  }

  configure(options = {}) {
    Object.assign(this, options);
  }

  emit(name, detail) {
    this.dispatchEvent(new CustomEvent(name, { detail }));
  }

  reset() {
    if (this.dragActive) this.emit('dragend', {});
    this.dragActive = false;
    this.phase = 'idle';
    this.anchor = null;
    this.trail = [];
  }

  update(point, now = Date.now()) {
    if (!this.enabled) return;
    if (!point) {
      if (this.dragActive) {
        this.dragActive = false;
        this.emit('dragend', { released: true });
      }
      this.phase = 'idle';
      this.anchor = null;
      return;
    }
    this.trail.push({ ...point, t: now });
    if (this.trail.length > 90) this.trail.shift();

    if (this.phase === 'scroll') {
      if (point.y < this.scrollZone) {
        if (now - this.lastScrollAt > 120) {
          this.lastScrollAt = now;
          this.emit('scroll', { dy: this.scrollSpeed });
        }
      } else if (point.y > 1 - this.scrollZone) {
        if (now - this.lastScrollAt > 120) {
          this.lastScrollAt = now;
          this.emit('scroll', { dy: -this.scrollSpeed });
        }
      }
      return;
    }

    if (this.phase === 'idle' || this.phase === 'moved') {
      if (!this.anchor || dist(point.x, point.y, this.anchor.x, this.anchor.y) > this.moveTolerance) {
        this.anchor = { x: point.x, y: point.y };
        this.enteredAt = now;
        if (this.phase === 'moved' && this.dragActive) {
          this.emit('dragmove', { x: point.x, y: point.y });
          return;
        }
        this.phase = 'hovering';
      }
      return;
    }

    if (this.phase === 'hovering') {
      const moved = dist(point.x, point.y, this.anchor.x, this.anchor.y);
      if (moved > this.moveTolerance) {
        this.anchor = { x: point.x, y: point.y };
        this.enteredAt = now;
        return;
      }
      if (now - this.enteredAt >= this.rightClickMs && now - this.lastClickAt > this.cooldownMs) {
        this.lastClickAt = now;
        this.phase = 'moved';
        this.emit('rightclick', { x: point.x, y: point.y });
        return;
      }
      if (now - this.enteredAt >= this.dwellMs && now - this.lastClickAt > this.cooldownMs) {
        this.lastClickAt = now;
        this.phase = 'moved';
        this.emit('click', { x: point.x, y: point.y });
      }
    }
  }

  setPhase(phase) {
    this.phase = phase;
    if (phase !== 'dragging' && this.dragActive) {
      this.dragActive = false;
      this.emit('dragend', {});
    }
  }

  startDrag(point) {
    this.dragActive = true;
    this.phase = 'dragging';
    this.emit('dragstart', { x: point.x, y: point.y });
  }

  get progress() {
    if (this.phase !== 'hovering') return 0;
    return clamp((Date.now() - this.enteredAt) / this.dwellMs, 0, 1);
  }
}
