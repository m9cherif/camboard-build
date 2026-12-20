import { clamp, KalmanFilter, dist } from './geometry.js?v=0.4.21';
import { connectedComponents } from './detector.js?v=0.4.21';
import { OneEuroFilter, AdaptiveGate, refineCentroid } from './precision.js?v=0.4.21';

export function rgbToHsv(r, g, b) {
  r /= 255; g /= 255; b /= 255;
  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  const d = max - min;
  let h = 0;
  if (d > 1e-6) {
    if (max === r) h = ((g - b) / d) % 6;
    else if (max === g) h = (b - r) / d + 2;
    else h = (r - g) / d + 4;
    h *= 60;
    if (h < 0) h += 360;
  }
  const s = max < 1e-6 ? 0 : d / max;
  return [h, s, max];
}

export const DEFAULT_TARGETS = [
  { name: 'red', h: 0, hueTol: 22, s: 0.45, v: 0.35, satMin: 0.32, valMin: 0.28 },
  { name: 'green', h: 120, hueTol: 40, s: 0.4, v: 0.3, satMin: 0.3, valMin: 0.25 },
  { name: 'blue', h: 220, hueTol: 38, s: 0.4, v: 0.3, satMin: 0.32, valMin: 0.25 },
  { name: 'orange', h: 28, hueTol: 18, s: 0.5, v: 0.35, satMin: 0.4, valMin: 0.3 },
  { name: 'magenta', h: 315, hueTol: 26, s: 0.4, v: 0.3, satMin: 0.32, valMin: 0.25 },
  { name: 'yellow', h: 55, hueTol: 18, s: 0.5, v: 0.4, satMin: 0.42, valMin: 0.42 },
  { name: 'finger', label: 'Finger / skin', kind: 'skin', h: 22, hueTol: 32, s: 0.3, v: 0.35, satMin: 0.1, valMin: 0.1, maxBlobFrac: 0.68 },
];

export function hueDistance(a, b) {
  const d = Math.abs(a - b) % 360;
  return d > 180 ? 360 - d : d;
}

export function matchesHsv(hsv, target) {
  const [h, s, v] = hsv;
  if (v < target.valMin || s < target.satMin) return 0;
  const dh = hueDistance(h, target.h);
  if (dh > target.hueTol) return 0;
  const weight = (1 - dh / target.hueTol) * clamp((s - target.satMin) / 0.4, 0, 1) * clamp((v - target.valMin) / 0.4, 0, 1);
  return weight;
}

export function skinRgbWeight(r, g, b) {
  if (r < 45 || !(r >= g * 0.96) || !(g >= b * 0.72) || r - b < 8) return 0;
  const y = 0.299 * r + 0.587 * g + 0.114 * b;
  if (y < 35) return 0;
  const cb = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b;
  const cr = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b;
  if (cb < 72 || cb > 138 || cr < 130 || cr > 184 || cr - cb < 14) return 0;
  const quality = clamp(1 - Math.abs(cr - 153) / 28, 0, 1) * 0.5
    + clamp(1 - Math.abs(cb - 108) / 32, 0, 1) * 0.5;
  return 0.35 + 0.5 * quality;
}

export function learnTarget(image, cx, cy, radius = 6) {
  const samples = [];
  for (let dy = -radius; dy <= radius; dy++) {
    for (let dx = -radius; dx <= radius; dx++) {
      const x = clamp(Math.round(cx + dx), 0, image.width - 1);
      const y = clamp(Math.round(cy + dy), 0, image.height - 1);
      const i = (y * image.width + x) * 4;
      const hsv = rgbToHsv(image.data[i], image.data[i + 1], image.data[i + 2]);
      if (hsv[1] > 0.2 && hsv[2] > 0.2) samples.push(hsv);
    }
  }
  if (!samples.length) return null;
  let sx = 0, sy = 0;
  for (const [h] of samples) {
    sx += Math.cos((h * Math.PI) / 180);
    sy += Math.sin((h * Math.PI) / 180);
  }
  const meanH = ((Math.atan2(sy, sx) * 180) / Math.PI + 360) % 360;
  const hueSpread = samples.reduce((m, [h]) => Math.max(m, hueDistance(h, meanH)), 0);
  const meanS = samples.reduce((s, p) => s + p[1], 0) / samples.length;
  const meanV = samples.reduce((s, p) => s + p[2], 0) / samples.length;
  return {
    name: 'custom',
    h: meanH,
    hueTol: clamp(hueSpread * 1.7 + 12, 14, 55),
    satMin: clamp(meanS * 0.42, 0.12, 0.72),
    valMin: clamp(meanV * 0.32, 0.1, 0.7),
    samples: samples.length,
  };
}

function effectiveTarget(target, sensitivity) {
  const s = clamp(sensitivity ?? 0.35, 0.05, 0.95);
  const factor = s <= 0.35 ? 0.74 + 0.26 * (s / 0.35) : 1 + 0.75 * ((s - 0.35) / 0.6);
  const floor = 1 / Math.pow(factor, 0.8);
  return {
    ...target,
    hueTol: target.hueTol * factor,
    satMin: target.satMin * floor,
    valMin: target.valMin * floor,
  };
}

function countsForEdge(c, mw, mh, edge) {
  let count = 0;
  for (const idx of c.pixels) {
    const x = idx % mw;
    const y = (idx / mw) | 0;
    if (edge === 0 && x === 0) count++;
    else if (edge === 1 && x === mw - 1) count++;
    else if (edge === 2 && y === 0) count++;
    else if (edge === 3 && y === mh - 1) count++;
  }
  return count;
}

function fingertipFromBlob(c, bx, by, mw, mh, sx, sy, seed = null) {
  const counts = [0, 0, 0, 0];
  for (const idx of c.pixels) {
    const x = idx % mw;
    const y = (idx / mw) | 0;
    if (x === 0) counts[0]++;
    if (x === mw - 1) counts[1]++;
    if (y === 0) counts[2]++;
    if (y === mh - 1) counts[3]++;
  }
  const bw = Math.max(1, c.maxX - c.minX + 1);
  const bh = Math.max(1, c.maxY - c.minY + 1);
  const coverage = [counts[0] / bh, counts[1] / bh, counts[2] / bw, counts[3] / bw];
  const maxCoverage = Math.max(...coverage);
  let ax = 0, ay = 0, an = 0;
  if (maxCoverage >= 0.28 && Math.max(...counts) >= 3) {
    const threshold = maxCoverage * 0.65;
    for (const idx of c.pixels) {
      const x = idx % mw;
      const y = (idx / mw) | 0;
      const use = (x === 0 && coverage[0] >= threshold)
        || (x === mw - 1 && coverage[1] >= threshold)
        || (y === 0 && coverage[2] >= threshold)
        || (y === mh - 1 && coverage[3] >= threshold);
      if (use) { ax += x; ay += y; an++; }
    }
  }
  if (!an) {
    const floorY = c.maxY - Math.max(1, Math.floor((c.maxY - c.minY) * 0.15));
    for (const idx of c.pixels) {
      const x = idx % mw;
      const y = (idx / mw) | 0;
      if (y >= floorY) { ax += x; ay += y; an++; }
    }
  }
  const anchorX = an ? ax / an : bx;
  const anchorY = an ? ay / an : by;

  const lw = bw + 2;
  const lh = bh + 2;
  const mask = new Uint8Array(lw * lh);
  for (const idx of c.pixels) {
    const x = idx % mw;
    const y = (idx / mw) | 0;
    mask[(y - c.minY + 1) * lw + (x - c.minX + 1)] = 1;
  }
  const dist = new Uint16Array(lw * lh);
  const queue = new Int32Array(c.pixels.length);
  let head = 0;
  let tail = 0;
  for (let y = 1; y <= bh; y++) {
    for (let x = 1; x <= bw; x++) {
      const p = y * lw + x;
      if (!mask[p]) continue;
      if (!mask[p - 1] || !mask[p + 1] || !mask[p - lw] || !mask[p + lw]) {
        dist[p] = 1;
        queue[tail++] = p;
      }
    }
  }
  while (head < tail) {
    const p = queue[head++];
    const y = (p / lw) | 0;
    const x = p - y * lw;
    if (x > 1 && mask[p - 1] && !dist[p - 1]) { dist[p - 1] = dist[p] + 1; queue[tail++] = p - 1; }
    if (x < lw - 2 && mask[p + 1] && !dist[p + 1]) { dist[p + 1] = dist[p] + 1; queue[tail++] = p + 1; }
    if (y > 1 && mask[p - lw] && !dist[p - lw]) { dist[p - lw] = dist[p] + 1; queue[tail++] = p - lw; }
    if (y < lh - 2 && mask[p + lw] && !dist[p + lw]) { dist[p + lw] = dist[p] + 1; queue[tail++] = p + lw; }
  }
  const thinLimit = Math.max(3, Math.max(mw, mh) * 0.07);
  const thin = [];
  for (const idx of c.pixels) {
    const x = idx % mw;
    const y = (idx / mw) | 0;
    const lx = x - c.minX + 1;
    const ly = y - c.minY + 1;
    const p = ly * lw + lx;
    const d = dist[p];
    if (d < 2 || d > thinLimit) continue;
    let isMax = true;
    for (let oy = -1; oy <= 1 && isMax; oy++) {
      for (let ox = -1; ox <= 1; ox++) {
        if (!ox && !oy) continue;
        const np = (ly + oy) * lw + (lx + ox);
        const nd = mask[np] ? dist[np] : 0;
        if (nd > d) { isMax = false; break; }
      }
    }
    if (isMax) thin.push(idx);
  }
  if (!thin.length) return null;

  let pool = thin;
  if (Array.isArray(seed) && seed.length === 2 && Number.isFinite(seed[0]) && Number.isFinite(seed[1])) {
    const sgx = seed[0] / sx;
    const sgy = seed[1] / sy;
    const radius = Math.max(5, Math.max(mw, mh) * 0.12);
    const near = thin.filter((idx) => {
      const x = idx % mw;
      const y = (idx / mw) | 0;
      return Math.hypot(x - sgx, y - sgy) <= radius;
    });
    if (near.length) pool = near;
  }
  let maxDist = 0;
  for (const idx of pool) {
    const x = idx % mw;
    const y = (idx / mw) | 0;
    const d = Math.hypot(x - anchorX, y - anchorY);
    if (d > maxDist) maxDist = d;
  }
  let tx = 0, ty = 0, n = 0;
  const band = Math.max(1.1, 3 / Math.max(1, sx));
  for (const idx of pool) {
    const x = idx % mw;
    const y = (idx / mw) | 0;
    const d = Math.hypot(x - anchorX, y - anchorY);
    if (d >= maxDist - band) { tx += x; ty += y; n++; }
  }
  if (!n) return null;
  const centerX = tx / n;
  const centerY = ty / n;
  const refineRadius = Math.max(4, thinLimit * 1.6);
  let localMax = 0;
  for (const idx of c.pixels) {
    const x = idx % mw;
    const y = (idx / mw) | 0;
    if (Math.hypot(x - centerX, y - centerY) > refineRadius) continue;
    const d = Math.hypot(x - anchorX, y - anchorY);
    if (d > localMax) localMax = d;
  }
  let rx = 0, ry = 0, rn = 0;
  const refineBand = Math.max(1.2, 2.5 / Math.max(1, Math.min(sx, sy)));
  for (const idx of c.pixels) {
    const x = idx % mw;
    const y = (idx / mw) | 0;
    if (Math.hypot(x - centerX, y - centerY) > refineRadius) continue;
    const d = Math.hypot(x - anchorX, y - anchorY);
    if (d >= localMax - refineBand) { rx += x; ry += y; rn++; }
  }
  if (!rn) return [centerX * sx, centerY * sy];
  return [(rx / rn) * sx, (ry / rn) * sy];
}

export class MarkerTracker {
  constructor(options = {}) {
    this.maxDim = options.maxDim || 220;
    this.minBlob = options.minBlob || 4;
    this.maxBlobFrac = options.maxBlobFrac || 0.25;
    this.sensitivity = options.sensitivity ?? 0.35;
    this.kalman = new KalmanFilter();
    this.filterX = new OneEuroFilter();
    this.filterY = new OneEuroFilter();
    this.gate = new AdaptiveGate({ maxMiss: 6 });
    this.lastDetectAt = 0;
    this.lostFrames = 0;
    this.lastSeen = null;
    this.lastCentroid = null;
    this.lastKind = null;
    this.tipDir = [0, -1];
    this.prevLuma = null;
    this.confidence = 0;
    this.activeTarget = null;
    this.seedPoint = null;
    this.seedFrames = 0;
  }

  learn(image, cx, cy, radius) {
    this.target = learnTarget(image, cx, cy, radius) || this.target;
    this.reset();
    return this.target;
  }

  seed(x, y, frames = 8) {
    if (!Number.isFinite(x) || !Number.isFinite(y)) return;
    const seed = [clamp(x, 0, 1), clamp(y, 0, 1)];
    const hadTrack = Boolean(this.gate.point && !this.gate.lost && this.lastSeen);
    const drift = hadTrack ? dist(this.gate.point[0], this.gate.point[1], seed[0], seed[1]) : 1;
    this.seedPoint = seed;
    this.seedFrames = Math.max(1, Math.round(frames));
    this.lostFrames = 0;
    if (!hadTrack || drift > 0.12) {
      this.lastSeen = null;
      this.gate.point = [...seed];
      this.gate.vx = 0;
      this.gate.vy = 0;
      this.gate.misses = 0;
      this.filterX.reset();
      this.filterY.reset();
      this.kalman.reset();
    }
  }

  detect(image, target = this.target, roi = null) {
    if (!target) return null;
    const scale = Math.min(1, this.maxDim / Math.max(image.width, image.height));
    const mw = Math.max(16, Math.round(image.width * scale));
    const mh = Math.max(16, Math.round(image.height * scale));
    const sx = image.width / mw;
    const sy = image.height / mh;
    const luma = new Float32Array(mw * mh);
    for (let y = 0; y < mh; y++) {
      const oy = Math.min(image.height - 1, Math.floor(y * sy));
      for (let x = 0; x < mw; x++) {
        const ox = Math.min(image.width - 1, Math.floor(x * sx));
        const i = (oy * image.width + ox) * 4;
        luma[y * mw + x] = 0.299 * image.data[i] + 0.587 * image.data[i + 1] + 0.114 * image.data[i + 2];
      }
    }
    const prevLuma = this.prevLuma && this.prevLuma.length === luma.length ? this.prevLuma : null;
    this.prevLuma = luma;

    const attempt = (t, restrict) => {
      const eff = effectiveTarget(t, this.sensitivity);
      const mask = new Uint8Array(mw * mh);
      const weight = new Float32Array(mw * mh);
      const bounds = restrict && roi
        ? {
          x0: clamp(Math.floor(roi.x0 / sx), 0, mw - 1),
          y0: clamp(Math.floor(roi.y0 / sy), 0, mh - 1),
          x1: clamp(Math.ceil(roi.x1 / sx), 1, mw),
          y1: clamp(Math.ceil(roi.y1 / sy), 1, mh),
        }
        : { x0: 0, y0: 0, x1: mw, y1: mh };
      for (let y = bounds.y0; y < bounds.y1; y++) {
        const oy = Math.min(image.height - 1, Math.floor(y * sy));
        for (let x = bounds.x0; x < bounds.x1; x++) {
          const ox = Math.min(image.width - 1, Math.floor(x * sx));
          const i = (oy * image.width + ox) * 4;
          const r = image.data[i], g = image.data[i + 1], b = image.data[i + 2];
          const w = t.kind === 'skin'
            ? skinRgbWeight(r, g, b)
            : matchesHsv(rgbToHsv(r, g, b), eff);
          if (w > 0) {
            const idx = y * mw + x;
            mask[idx] = 1;
            weight[idx] = w;
          }
        }
      }
      const comps = connectedComponents(mask, mw, mh, this.minBlob);
      const maxFrac = t.maxBlobFrac ?? this.maxBlobFrac;
      let records = comps
        .filter((c) => c.size <= mw * mh * maxFrac)
        .map((c) => {
          let sumW = 0, cx = 0, cy = 0, delta = 0;
          for (const idx of c.pixels) {
            const w = weight[idx] || 0.5;
            cx += (idx % mw) * w;
            cy += ((idx / mw) | 0) * w;
            sumW += w;
            if (prevLuma) delta += Math.abs(luma[idx] - prevLuma[idx]);
          }
          const bx = cx / sumW;
          const by = cy / sumW;
          const fx = bx * sx;
          const fy = by * sy;
          const bw = c.maxX - c.minX + 1;
          const bh = c.maxY - c.minY + 1;
          const fill = c.size / (bw * bh);
          const aspect = Math.max(bw, bh) / Math.max(1, Math.min(bw, bh));
          const circularity = clamp(fill / clamp(aspect, 1, 2.2), 0, 1);
          const seedActive = t.kind === 'skin' && this.seedFrames > 0 && Array.isArray(this.seedPoint);
          const proximity = seedActive
            ? clamp(1 - dist(bx / mw, by / mh, this.seedPoint[0], this.seedPoint[1]) / 0.55, 0, 1)
            : this.lastSeen
              ? clamp(1 - dist(fx, fy, this.lastSeen[0], this.lastSeen[1]) / (image.width * 0.5), 0, 1)
              : 0.5;
          const motion = prevLuma ? clamp((delta / c.size) / 35, 0, 1) : 0;
          const matchQuality = clamp(sumW / c.size, 0, 1);
          const bottomContact = c.maxY >= mh - 1 ? clamp(countsForEdge(c, mw, mh, 3) / Math.max(1, bw), 0, 1) : 0;
          const leftContact = c.minX <= 0 ? clamp(countsForEdge(c, mw, mh, 0) / Math.max(1, bh), 0, 1) : 0;
          const rightContact = c.maxX >= mw - 1 ? clamp(countsForEdge(c, mw, mh, 1) / Math.max(1, bh), 0, 1) : 0;
          const sideContact = Math.max(leftContact, rightContact);
          const widthFrac = bw / mw;
          const heightFrac = bh / mh;
          const areaFrac = c.size / (mw * mh);
          const screenLike = (widthFrac > 0.6 && heightFrac > 0.25 && fill > 0.5 && areaFrac > 0.18 && aspect < 2.6)
            || (widthFrac > 0.65 && areaFrac > 0.35 && fill > 0.5 && aspect < 2.6);
          const deskLike = widthFrac > 0.7 && heightFrac < 0.35 && bottomContact > 0.25;
          const flatBand = aspect > 4 && fill < 0.65;
          const plausibleHand = !(screenLike || deskLike || flatBand);
          let seedScore = 0;
          if (seedActive) {
            const x0 = c.minX / mw, x1 = (c.maxX + 1) / mw;
            const y0 = c.minY / mh, y1 = (c.maxY + 1) / mh;
            const dx = Math.max(x0 - this.seedPoint[0], 0, this.seedPoint[0] - x1);
            const dy = Math.max(y0 - this.seedPoint[1], 0, this.seedPoint[1] - y1);
            seedScore = clamp(1 - Math.hypot(dx, dy) / 0.24, 0, 1);
          }
          let score;
          if (t.kind === 'skin') {
            const areaFrac = c.size / (mw * mh);
            const sizeScore = clamp(c.size / 420, 0, 1) * clamp(1 - Math.max(0, areaFrac - 0.45) * 1.1, 0.35, 1);
            const down = clamp((by / mh - 0.12) / 0.72, 0, 1);
            const bottom = clamp((c.maxY / mh - 0.25) / 0.75, 0, 1);
            const elongation = clamp((aspect - 1) / 1.5, 0, 1);
            const edge = Math.max(bottomContact, sideContact * 0.4);
            const compactUpperBlob = !bottomContact && c.minY / mh < 0.45 && by / mh < 0.58
              && (aspect < 1.5 || fill > 0.58);
            score = sizeScore * 0.12 + down * 0.14 + bottom * 0.06 + edge * 0.18
              + elongation * 0.13 + motion * 0.24 + proximity * 0.18 + seedScore * 0.55;
            if (compactUpperBlob && seedScore < 0.5) score *= 0.46;
          } else {
            score = clamp(c.size / 90, 0, 1) * 0.5 + circularity * 0.3 + proximity * 0.2;
          }
          score *= 0.35 + 0.65 * matchQuality;
          if (t.kind === 'skin') score *= 0.45 + 0.55 * matchQuality;
          return { c, bx, by, x: fx, y: fy, size: c.size, bbox: [c.minX * sx, c.minY * sy, bw * sx, bh * sy], fill, aspect, circularity, motion, matchQuality, score, seedScore, bottomContact, plausibleHand };
        })
        .sort((a, b) => b.score - a.score);
      let focused = false;
      if (t.kind === 'skin') {
        const seedActive = this.seedFrames > 0 && Array.isArray(this.seedPoint);
        if (seedActive) {
          records = records.filter((r) => r.seedScore > 0.02);
          focused = records.length > 0;
        } else {
          records = records.filter((r) => r.plausibleHand);
          const focus = this.lastSeen && !this.gate.lost ? this.gate.predict() : null;
          if (focus) {
            const speed = Math.hypot(this.gate.vx, this.gate.vy);
            const radius = clamp(0.24 + speed * 0.08 + this.gate.misses * 0.03, 0.24, 0.5);
            const near = records.filter((r) => {
              const x0 = r.bbox[0] / image.width;
              const y0 = r.bbox[1] / image.height;
              const x1 = (r.bbox[0] + r.bbox[2]) / image.width;
              const y1 = (r.bbox[1] + r.bbox[3]) / image.height;
              const dx = Math.max(x0 - focus[0], 0, focus[0] - x1);
              const dy = Math.max(y0 - focus[1], 0, focus[1] - y1);
              return Math.hypot(dx, dy) <= radius;
            });
            if (near.length) {
              records = near;
              focused = true;
            }
          }
        }
      }
      return { t, records, focused };
    };

    const skinTarget = target.kind === 'skin';
    let selected = attempt(target, !skinTarget);
    if (!skinTarget) {
      const finger = DEFAULT_TARGETS.find((t) => t.kind === 'skin');
      if (finger) {
        const alt = attempt(finger, false);
        const markerScore = selected.records[0]?.score || 0;
        const skinScore = alt.records[0]?.score || 0;
        if (skinScore > markerScore && skinScore > 0.12) selected = alt;
      }
    }
    const bestRec = selected.records[0];
    if (!bestRec) {
      this.lostFrames++;
      this.gate.miss();
      this.confidence *= 0.6;
      this.activeTarget = null;
      return null;
    }
    const active = selected.t;
    if (active.kind === 'skin' && this.seedFrames > 0 && bestRec.seedScore < 0.08) {
      this.seedFrames = 0;
      this.seedPoint = null;
      this.lostFrames++;
      this.gate.miss();
      this.confidence *= 0.6;
      this.activeTarget = null;
      return null;
    }
    const now = (typeof performance !== 'undefined' ? performance.now() : Date.now()) / 1000;
    const dt = this.lastDetectAt ? clamp(now - this.lastDetectAt, 1 / 240, 0.5) : 1 / 30;
    this.lastDetectAt = now;
    const eff = effectiveTarget(active, this.sensitivity);
    const sample = (px, py) => {
      const ix = clamp(Math.round(px), 0, image.width - 1);
      const iy = clamp(Math.round(py), 0, image.height - 1);
      const i = (iy * image.width + ix) * 4;
      return matchesHsv(rgbToHsv(image.data[i], image.data[i + 1], image.data[i + 2]), eff);
    };
    if (active.kind !== 'skin') {
      const refined = refineCentroid(sample, bestRec.x, bestRec.y, 6, 2);
      if (refined) {
        bestRec.x = refined[0];
        bestRec.y = refined[1];
      }
    } else {
      const seededTip = this.seedFrames > 0 && Array.isArray(this.seedPoint)
        ? [this.seedPoint[0] * image.width, this.seedPoint[1] * image.height]
        : null;
      const priorTip = seededTip || (this.lastSeen && !this.gate.lost ? this.lastSeen : null);
      const tip = fingertipFromBlob(bestRec.c, bestRec.bx, bestRec.by, mw, mh, sx, sy, priorTip);
      if (!tip) {
        this.lostFrames++;
        this.gate.miss();
        this.confidence *= 0.6;
        this.activeTarget = null;
        return null;
      }
      const dx = tip[0] - bestRec.bx * sx;
      const dy = tip[1] - bestRec.by * sy;
      const len = Math.hypot(dx, dy) || 1;
      this.tipDir = [dx / len, dy / len];
      bestRec.x = tip[0];
      bestRec.y = tip[1];
    }
    if (active.kind === 'skin' && this.lastSeen && this.seedFrames <= 0 && selected.focused) {
      const jumpLimit = Math.max(image.width, image.height) * 0.22;
      if (Math.hypot(bestRec.x - this.lastSeen[0], bestRec.y - this.lastSeen[1]) > jumpLimit) {
        this.lostFrames++;
        this.gate.miss();
        this.confidence *= 0.6;
        this.activeTarget = null;
        return null;
      }
    }
    if (active.kind === 'skin' && this.seedFrames > 0) {
      if (bestRec.score >= 0.24) {
        this.seedPoint = [bestRec.x / image.width, bestRec.y / image.height];
        this.seedFrames = Math.max(this.seedFrames, 12);
      } else {
        this.seedFrames = Math.max(0, this.seedFrames - 1);
        if (this.seedFrames === 0) this.seedPoint = null;
      }
    } else if (this.seedFrames > 0) {
      this.seedFrames--;
    }
    this.lastKind = active.kind || null;
    this.lastCentroid = [bestRec.bx * sx, bestRec.by * sy];
    this.lostFrames = 0;
    this.confidence = clamp(bestRec.score, 0, 1);
    this.activeTarget = active.name;
    this.lastSeen = [bestRec.x, bestRec.y];
    const nx = bestRec.x / image.width;
    const ny = bestRec.y / image.height;
    this.gate.hit(nx, ny, dt);
    const fx = this.filterX.filter(nx, now) * image.width;
    const fy = this.filterY.filter(ny, now) * image.height;
    const smoothed = this.kalman.update([bestRec.x, bestRec.y], dt);
    return {
      raw: [bestRec.x, bestRec.y],
      x: fx,
      y: fy,
      smoothed,
      velocity: [this.filterX.velocity * image.width, this.filterY.velocity * image.height],
      confidence: this.confidence,
      target: active.name || active.kind || 'marker',
      kind: active.kind || 'marker',
      blob: {
        x: bestRec.x,
        y: bestRec.y,
        size: bestRec.size,
        bbox: bestRec.bbox,
        fill: bestRec.fill,
        aspect: bestRec.aspect,
        circularity: bestRec.circularity,
        motion: bestRec.motion,
        matchQuality: bestRec.matchQuality,
        score: bestRec.score,
      },
      alternatives: selected.records.slice(1, 4).map((r) => ({ x: r.x, y: r.y, size: r.size, score: r.score })),
      dt,
    };
  }

  reset() {
    this.kalman.reset();
    this.filterX.reset();
    this.filterY.reset();
    this.gate.reset();
    this.lastDetectAt = 0;
    this.lastSeen = null;
    this.lastCentroid = null;
    this.lastKind = null;
    this.tipDir = [0, -1];
    this.prevLuma = null;
    this.activeTarget = null;
    this.confidence = 0;
    this.lostFrames = 0;
    this.seedPoint = null;
    this.seedFrames = 0;
  }
}
