import { clamp, KalmanFilter, dist } from './geometry.js';
import { connectedComponents } from './detector.js';
import { OneEuroFilter, AdaptiveGate, refineCentroid } from './precision.js';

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

export class MarkerTracker {
  constructor(options = {}) {
    this.maxDim = options.maxDim || 220;
    this.minBlob = options.minBlob || 4;
    this.maxBlobFrac = options.maxBlobFrac || 0.25;
    this.kalman = new KalmanFilter();
    this.filterX = new OneEuroFilter();
    this.filterY = new OneEuroFilter();
    this.gate = new AdaptiveGate({ maxMiss: 6 });
    this.lastDetectAt = 0;
    this.lostFrames = 0;
    this.lastSeen = null;
    this.confidence = 0;
  }

  learn(image, cx, cy, radius) {
    this.target = learnTarget(image, cx, cy, radius) || this.target;
    return this.target;
  }

  detect(image, target = this.target, roi = null) {
    if (!target) return null;
    const scale = Math.min(1, this.maxDim / Math.max(image.width, image.height));
    const mw = Math.max(16, Math.round(image.width * scale));
    const mh = Math.max(16, Math.round(image.height * scale));
    const mask = new Uint8Array(mw * mh);
    const weight = new Float32Array(mw * mh);
    const sx = image.width / mw;
    const sy = image.height / mh;
    const bounds = roi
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
        const w = matchesHsv(rgbToHsv(image.data[i], image.data[i + 1], image.data[i + 2]), target);
        if (w > 0) {
          mask[y * mw + x] = 1;
          weight[y * mw + x] = w;
        }
      }
    }
    const comps = connectedComponents(mask, mw, mh, this.minBlob);
    const blobs = comps
      .filter((c) => c.size <= mw * mh * this.maxBlobFrac)
      .map((c) => {
        let sumW = 0, cx = 0, cy = 0;
        for (const idx of c.pixels) {
          const w = weight[idx] || 0.5;
          cx += (idx % mw) * w;
          cy += ((idx / mw) | 0) * w;
          sumW += w;
        }
        const bx = cx / sumW;
        const by = cy / sumW;
        const bw = c.maxX - c.minX + 1;
        const bh = c.maxY - c.minY + 1;
        const fill = c.size / (bw * bh);
        const aspect = Math.max(bw, bh) / Math.max(1, Math.min(bw, bh));
        const circularity = clamp(fill / clamp(aspect, 1, 2.2), 0, 1);
        let proximity = 1;
        if (this.lastSeen) {
          proximity = clamp(1 - dist(bx * sx, by * sy, this.lastSeen[0], this.lastSeen[1]) / (image.width * 0.5), 0, 1);
        }
        const score = clamp(c.size / 90, 0, 1) * 0.5 + circularity * 0.3 + proximity * 0.2;
        return {
          x: bx * sx,
          y: by * sy,
          size: c.size,
          bbox: [c.minX * sx, c.minY * sy, bw * sx, bh * sy],
          fill,
          aspect,
          circularity,
          score,
        };
      })
      .sort((a, b) => b.score - a.score);
    if (!blobs.length) {
      this.lostFrames++;
      this.gate.miss();
      this.confidence *= 0.6;
      return null;
    }
    const best = blobs[0];
    const now = (typeof performance !== 'undefined' ? performance.now() : Date.now()) / 1000;
    const dt = this.lastDetectAt ? clamp(now - this.lastDetectAt, 1 / 240, 0.5) : 1 / 30;
    this.lastDetectAt = now;
    const sample = (px, py) => {
      const ix = clamp(Math.round(px), 0, image.width - 1);
      const iy = clamp(Math.round(py), 0, image.height - 1);
      const i = (iy * image.width + ix) * 4;
      return matchesHsv(rgbToHsv(image.data[i], image.data[i + 1], image.data[i + 2]), target);
    };
    const refined = refineCentroid(sample, best.x, best.y, 6, 2);
    if (refined) {
      best.x = refined[0];
      best.y = refined[1];
    }
    this.lostFrames = 0;
    this.confidence = clamp(best.score, 0, 1);
    this.lastSeen = [best.x, best.y];
    const nx = best.x / image.width;
    const ny = best.y / image.height;
    this.gate.hit(nx, ny, dt);
    const fx = this.filterX.filter(nx, now) * image.width;
    const fy = this.filterY.filter(ny, now) * image.height;
    const smoothed = this.kalman.update([best.x, best.y], dt);
    return {
      raw: [best.x, best.y],
      x: fx,
      y: fy,
      smoothed,
      velocity: [this.filterX.velocity * image.width, this.filterY.velocity * image.height],
      confidence: this.confidence,
      blob: best,
      alternatives: blobs.slice(1, 4),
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
    this.confidence = 0;
    this.lostFrames = 0;
  }
}
