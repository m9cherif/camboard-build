import { clamp, dist } from './geometry.js?v=0.4.19';

/** Low-latency adaptive smoother (Casiez et al., One Euro filter). */
export class OneEuroFilter {
  constructor({ minCutoff = 0.9, beta = 0.035, dCutoff = 1.0 } = {}) {
    this.minCutoff = minCutoff;
    this.beta = beta;
    this.dCutoff = dCutoff;
    this.x = null;
    this.dx = 0;
    this.t = null;
  }

  static alpha(cutoff, dt) {
    const tau = 1 / (2 * Math.PI * cutoff);
    return 1 / (1 + tau / dt);
  }

  reset() {
    this.x = null;
    this.dx = 0;
    this.t = null;
  }

  filter(value, t = performance.now() / 1000) {
    if (this.x === null) {
      this.x = value;
      this.t = t;
      return value;
    }
    const dt = Math.max(1e-3, t - this.t);
    this.t = t;
    const rawDx = (value - this.x) / dt;
    const edx = this.dx + OneEuroFilter.alpha(this.dCutoff, dt) * (rawDx - this.dx);
    this.dx = edx;
    const cutoff = this.minCutoff + this.beta * Math.abs(edx);
    const a = OneEuroFilter.alpha(cutoff, dt);
    this.x = this.x + a * (value - this.x);
    return this.x;
  }

  get velocity() {
    return this.dx;
  }
}

/**
 * Sub-pixel refinement of a weighted blob. `sample(x, y)` returns a weight in 0..1.
 * Returns null when the window holds no mass.
 */
export function refineCentroid(sample, x0, y0, radius = 6, iterations = 2) {
  let x = x0;
  let y = y0;
  for (let it = 0; it < iterations; it++) {
    let sw = 0;
    let sx = 0;
    let sy = 0;
    const cx = Math.round(x);
    const cy = Math.round(y);
    for (let dy = -radius; dy <= radius; dy++) {
      for (let dx = -radius; dx <= radius; dx++) {
        const w = sample(cx + dx, cy + dy);
        if (!w) continue;
        sw += w;
        sx += (cx + dx) * w;
        sy += (cy + dy) * w;
      }
    }
    if (sw <= 1e-6) return null;
    const nx = sx / sw;
    const ny = sy / sw;
    const moved = Math.hypot(nx - x, ny - y);
    x = nx;
    y = ny;
    if (moved < 0.02) break;
  }
  return [x, y];
}

/**
 * Restricts tracking to a window around the predicted position. The window grows
 * while the marker is missing and collapses to a full search when lost.
 */
export class AdaptiveGate {
  constructor({ base = 0.14, grow = 0.02, max = 0.45, maxMiss = 6 } = {}) {
    this.base = base;
    this.grow = grow;
    this.max = max;
    this.maxMiss = maxMiss;
    this.point = null;
    this.vx = 0;
    this.vy = 0;
    this.misses = 0;
  }

  reset() {
    this.point = null;
    this.vx = 0;
    this.vy = 0;
    this.misses = 0;
  }

  get lost() {
    return this.point === null || this.misses > this.maxMiss;
  }

  hit(x, y, dt = 1 / 30) {
    if (this.point) {
      const alpha = 0.35;
      this.vx = this.vx * (1 - alpha) + ((x - this.point[0]) / Math.max(dt, 1e-3)) * alpha;
      this.vy = this.vy * (1 - alpha) + ((y - this.point[1]) / Math.max(dt, 1e-3)) * alpha;
    }
    this.point = [x, y];
    this.misses = 0;
  }

  miss() {
    this.misses++;
  }

  predict(dt = 1 / 30) {
    if (!this.point) return null;
    return [this.point[0] + this.vx * dt, this.point[1] + this.vy * dt];
  }

  roi(width, height) {
    if (this.lost) return null;
    const predicted = this.predict();
    const speed = Math.hypot(this.vx, this.vy);
    const half = clamp(this.base + this.misses * this.grow + speed * 0.08, this.base, this.max);
    return {
      x0: clamp(Math.round((predicted[0] - half) * width), 0, width - 1),
      y0: clamp(Math.round((predicted[1] - half) * height), 0, height - 1),
      x1: clamp(Math.round((predicted[0] + half) * width), 1, width),
      y1: clamp(Math.round((predicted[1] + half) * height), 1, height),
      predicted,
    };
  }
}

export function median(values) {
  if (!values.length) return 0;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = sorted.length >> 1;
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
}

/**
 * Temporal consensus over recent board quads. A stable board yields a low spread;
 * a jittering detection is reported so the caller can ask for another frame.
 */
export class QuadConsensus {
  constructor(size = 5) {
    this.size = size;
    this.frames = [];
  }

  reset() {
    this.frames = [];
  }

  get count() {
    return this.frames.length;
  }

  push(corners) {
    if (!corners || corners.length !== 4) return null;
    this.frames.push(corners.map(([x, y]) => [x, y]));
    if (this.frames.length > this.size) this.frames.shift();
    return this.get();
  }

  get() {
    if (!this.frames.length) return null;
    const corners = [];
    for (let i = 0; i < 4; i++) {
      corners.push([
        median(this.frames.map((f) => f[i][0])),
        median(this.frames.map((f) => f[i][1])),
      ]);
    }
    let spread = 0;
    for (const frame of this.frames) {
      for (let i = 0; i < 4; i++) spread = Math.max(spread, dist(frame[i][0], frame[i][1], corners[i][0], corners[i][1]));
    }
    return { corners, spread, count: this.frames.length };
  }
}

/** Least-squares homography from N >= 4 point correspondences. */
export function fitHomographyN(src, dst) {
  if (!src || !dst || src.length < 4 || src.length !== dst.length) return null;
  const n = src.length;
  const ata = Array.from({ length: 8 }, () => new Array(8).fill(0));
  const atb = new Array(8).fill(0);
  const rows = [];
  for (let i = 0; i < n; i++) {
    const [x, y] = src[i];
    const [u, v] = dst[i];
    rows.push({ a: [x, y, 1, 0, 0, 0, -u * x, -u * y], b: u });
    rows.push({ a: [0, 0, 0, x, y, 1, -v * x, -v * y], b: v });
  }
  for (const { a, b } of rows) {
    for (let r = 0; r < 8; r++) {
      if (!a[r]) continue;
      atb[r] += a[r] * b;
      for (let c = 0; c < 8; c++) {
        if (a[c]) ata[r][c] += a[r] * a[c];
      }
    }
  }
  for (let i = 0; i < 8; i++) ata[i][i] += 1e-9;
  const m = ata.map((row, i) => [...row, atb[i]]);
  for (let col = 0; col < 8; col++) {
    let pivot = col;
    for (let r = col + 1; r < 8; r++) if (Math.abs(m[r][col]) > Math.abs(m[pivot][col])) pivot = r;
    if (Math.abs(m[pivot][col]) < 1e-12) return null;
    [m[col], m[pivot]] = [m[pivot], m[col]];
    const pv = m[col][col];
    for (let c = col; c <= 8; c++) m[col][c] /= pv;
    for (let r = 0; r < 8; r++) {
      if (r === col) continue;
      const f = m[r][col];
      if (Math.abs(f) < 1e-12) continue;
      for (let c = col; c <= 8; c++) m[r][c] -= f * m[col][c];
    }
  }
  return [...m.map((row) => row[8]), 1];
}

export function snapPoint(point, grid = 0.05) {
  if (!grid || grid <= 0) return { ...point };
  return { ...point, x: clamp(Math.round(point.x / grid) * grid, 0, 1), y: clamp(Math.round(point.y / grid) * grid, 0, 1) };
}

/** Compensates camera/processing latency using the measured velocity. */
export function predictPoint(point, velocity, latencyMs = 0) {
  if (!latencyMs || !velocity) return point;
  const dt = latencyMs / 1000;
  return { ...point, x: point.x + (velocity[0] || 0) * dt, y: point.y + (velocity[1] || 0) * dt };
}

export function confidenceGate(confidence, minimum = 0.22) {
  return confidence >= minimum;
}
