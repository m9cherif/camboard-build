export const EPS = 1e-9;

export function clamp(v, lo, hi) {
  return v < lo ? lo : v > hi ? hi : v;
}

export function dist(ax, ay, bx, by) {
  return Math.hypot(ax - bx, ay - by);
}

export function polygonArea(points) {
  let a = 0;
  for (let i = 0; i < points.length; i++) {
    const [x1, y1] = points[i];
    const [x2, y2] = points[(i + 1) % points.length];
    a += x1 * y2 - x2 * y1;
  }
  return Math.abs(a) / 2;
}

export function polygonCentroid(points) {
  let a = 0, cx = 0, cy = 0;
  for (let i = 0; i < points.length; i++) {
    const [x1, y1] = points[i];
    const [x2, y2] = points[(i + 1) % points.length];
    const f = x1 * y2 - x2 * y1;
    a += f;
    cx += (x1 + x2) * f;
    cy += (y1 + y2) * f;
  }
  if (Math.abs(a) < EPS) {
    const n = points.length || 1;
    return [points.reduce((s, p) => s + p[0], 0) / n, points.reduce((s, p) => s + p[1], 0) / n];
  }
  a *= 0.5;
  return [cx / (6 * a), cy / (6 * a)];
}

export function isConvex(points) {
  const n = points.length;
  if (n < 3) return false;
  let sign = 0;
  for (let i = 0; i < n; i++) {
    const [ax, ay] = points[i];
    const [bx, by] = points[(i + 1) % n];
    const [cx, cy] = points[(i + 2) % n];
    const cross = (bx - ax) * (cy - by) - (by - ay) * (cx - bx);
    if (Math.abs(cross) < EPS) continue;
    const s = cross > 0 ? 1 : -1;
    if (sign === 0) sign = s;
    else if (s !== sign) return false;
  }
  return sign !== 0;
}

export function pointInPolygon(points, x, y) {
  let inside = false;
  for (let i = 0, j = points.length - 1; i < points.length; j = i++) {
    const [xi, yi] = points[i];
    const [xj, yj] = points[j];
    const intersect = yi > y !== yj > y && x < ((xj - xi) * (y - yi)) / (yj - yi + EPS) + xi;
    if (intersect) inside = !inside;
  }
  return inside;
}

export function orderQuad(points) {
  const pts = points.map((p) => [p[0], p[1]]);
  const sums = pts.map((p) => p[0] + p[1]);
  const diffs = pts.map((p) => p[0] - p[1]);
  const tl = pts[sums.indexOf(Math.min(...sums))];
  const br = pts[sums.indexOf(Math.max(...sums))];
  const tr = pts[diffs.indexOf(Math.max(...diffs))];
  const bl = pts[diffs.indexOf(Math.min(...diffs))];
  return [tl, tr, br, bl];
}

export function homographyFromQuads(src, dst) {
  const a = [];
  const b = [];
  for (let i = 0; i < 4; i++) {
    const [x, y] = src[i];
    const [u, v] = dst[i];
    a.push([x, y, 1, 0, 0, 0, -u * x, -u * y]);
    a.push([0, 0, 0, x, y, 1, -v * x, -v * y]);
    b.push(u, v);
  }
  return solve8(a, b);
}

function solve8(a, b) {
  const m = a.map((row, i) => [...row, b[i]]);
  const n = m.length;
  for (let col = 0; col < n; col++) {
    let pivot = col;
    for (let r = col + 1; r < n; r++) {
      if (Math.abs(m[r][col]) > Math.abs(m[pivot][col])) pivot = r;
    }
    if (Math.abs(m[pivot][col]) < EPS) return null;
    [m[col], m[pivot]] = [m[pivot], m[col]];
    const pv = m[col][col];
    for (let c = col; c <= n; c++) m[col][c] /= pv;
    for (let r = 0; r < n; r++) {
      if (r === col) continue;
      const f = m[r][col];
      if (Math.abs(f) < EPS) continue;
      for (let c = col; c <= n; c++) m[r][c] -= f * m[col][c];
    }
  }
  const h = m.map((row) => row[n]);
  return [h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], 1];
}

export function applyHomography(h, x, y) {
  const d = h[6] * x + h[7] * y + h[8];
  if (Math.abs(d) < EPS) return [x, y];
  return [(h[0] * x + h[1] * y + h[2]) / d, (h[3] * x + h[4] * y + h[5]) / d];
}

export function invertHomography(h) {
  const [a, b, c, d, e, f, g, i, j] = h;
  const A = e * j - f * i;
  const B = -(b * j - c * i);
  const C = b * f - c * e;
  const D = -(d * j - f * g);
  const E = a * j - c * g;
  const F = -(a * f - c * d);
  const G = d * i - e * g;
  const H = -(a * i - b * g);
  const I = a * e - b * d;
  const det = a * A + b * D + c * G;
  if (Math.abs(det) < EPS) return null;
  return [A / det, B / det, C / det, D / det, E / det, F / det, G / det, H / det, I / det];
}

export function squareHomography(quad, width = 1, height = 1) {
  const ordered = orderQuad(quad);
  return homographyFromQuads(ordered, [[0, 0], [width, 0], [width, height], [0, height]]);
}

export function quadQuality(quad) {
  const q = orderQuad(quad);
  const [tl, tr, br, bl] = q;
  const top = dist(...tl, ...tr);
  const bottom = dist(...bl, ...br);
  const left = dist(...tl, ...bl);
  const right = dist(...tr, ...br);
  const w = (top + bottom) / 2;
  const h = (left + right) / 2;
  if (w < 1e-6 || h < 1e-6) return { score: 0, aspect: 0, rectangularity: 0 };
  const aspect = Math.max(w, h) / Math.min(w, h);
  const angleOf = (a, b, c) => {
    const v1 = [a[0] - b[0], a[1] - b[1]];
    const v2 = [c[0] - b[0], c[1] - b[1]];
    const dot = v1[0] * v2[0] + v1[1] * v2[1];
    const n = Math.hypot(...v1) * Math.hypot(...v2) + EPS;
    return (Math.acos(clamp(dot / n, -1, 1)) * 180) / Math.PI;
  };
  const angles = [angleOf(tl, tr, br), angleOf(tr, br, bl), angleOf(br, bl, tl), angleOf(bl, tl, tr)];
  const rectangularity = 1 - angles.reduce((s, a) => s + Math.abs(a - 90), 0) / (4 * 45);
  const convex = isConvex(q) ? 1 : 0;
  const score = clamp(rectangularity, 0, 1) * 0.6 + convex * 0.2 + clamp(1 - Math.abs(aspect - 1.55) / 1.6, 0, 1) * 0.2;
  return { score, aspect, rectangularity, convex: !!convex, angles };
}

export function lerpPoint(a, b, t) {
  return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
}

export function lineIntersection(p1, p2, p3, p4) {
  const d = (p1[0] - p2[0]) * (p3[1] - p4[1]) - (p1[1] - p2[1]) * (p3[0] - p4[0]);
  if (Math.abs(d) < EPS) return null;
  const a = p1[0] * p2[1] - p1[1] * p2[0];
  const b = p3[0] * p4[1] - p3[1] * p4[0];
  return [(a * (p3[0] - p4[0]) - (p1[0] - p2[0]) * b) / d, (a * (p3[1] - p4[1]) - (p1[1] - p2[1]) * b) / d];
}

export function polygonOutline(quad) {
  const q = orderQuad(quad);
  return [...q, q[0]];
}

export function pointLineDistance(px, py, a, b) {
  const dx = b[0] - a[0];
  const dy = b[1] - a[1];
  const len = Math.hypot(dx, dy) + EPS;
  return Math.abs(dy * px - dx * py + b[0] * a[1] - b[1] * a[0]) / len;
}

export class KalmanFilter {
  constructor({ processNoise = 0.012, measurementNoise = 0.08, velocityDamper = 0.86 } = {}) {
    this.q = processNoise;
    this.r = measurementNoise;
    this.damper = velocityDamper;
    this.x = null;
  }
  reset() {
    this.x = null;
  }
  predict(dt = 1 / 30) {
    if (!this.x) return null;
    const [px, py, vx, vy] = this.x;
    const nvx = vx * this.damper;
    const nvy = vy * this.damper;
    this.x = [px + nvx * dt * 60, py + nvy * dt * 60, nvx, nvy];
    this.px = this.x[0];
    this.py = this.x[1];
    return [this.x[0], this.x[1]];
  }
  update(z, dt = 1 / 30) {
    if (!this.x) {
      this.x = [z[0], z[1], 0, 0];
      return [z[0], z[1]];
    }
    this.predict(dt);
    const [px, py, vx, vy] = this.x;
    const gain = clamp(this.r / (this.r + this.q), 0.02, 0.95);
    const nx = px + gain * (z[0] - px);
    const ny = py + gain * (z[1] - py);
    this.x = [nx, ny, (nx - px) / Math.max(dt, 1e-3) / 60, (ny - py) / Math.max(dt, 1e-3) / 60];
    return [nx, ny];
  }
  get position() {
    return this.x ? [this.x[0], this.x[1]] : null;
  }
  get velocity() {
    return this.x ? [this.x[2], this.x[3]] : [0, 0];
  }
}
