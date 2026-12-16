import {
  clamp, orderQuad, polygonArea, quadQuality, pointInPolygon, lineIntersection,
  polygonCentroid, isConvex, dist, pointLineDistance,
} from './geometry.js';

export function toGray(image, maxDim = 256) {
  const scale = Math.min(1, maxDim / Math.max(image.width, image.height));
  const w = Math.max(24, Math.round(image.width * scale));
  const h = Math.max(24, Math.round(image.height * scale));
  const sx = image.width / w;
  const sy = image.height / h;
  const gray = new Float32Array(w * h);
  const data = image.data;
  for (let y = 0; y < h; y++) {
    const oy = Math.min(image.height - 1, Math.floor(y * sy));
    for (let x = 0; x < w; x++) {
      const ox = Math.min(image.width - 1, Math.floor(x * sx));
      const i = (oy * image.width + ox) * 4;
      gray[y * w + x] = 0.299 * data[i] + 0.587 * data[i + 1] + 0.114 * data[i + 2];
    }
  }
  return { gray, width: w, height: h };
}

export function integral(gray, w, h) {
  const sat = new Float64Array((w + 1) * (h + 1));
  for (let y = 0; y < h; y++) {
    let rowSum = 0;
    for (let x = 0; x < w; x++) {
      rowSum += gray[y * w + x];
      sat[(y + 1) * (w + 1) + (x + 1)] = sat[y * (w + 1) + (x + 1)] + rowSum;
    }
  }
  return sat;
}

export function boxMean(sat, w, h, cx, cy, r) {
  const x0 = clamp(cx - r, 0, w - 1) | 0;
  const y0 = clamp(cy - r, 0, h - 1) | 0;
  const x1 = clamp(cx + r, 0, w - 1) | 0;
  const y1 = clamp(cy + r, 0, h - 1) | 0;
  const area = (x1 - x0 + 1) * (y1 - y0 + 1);
  const sum = sat[(y1 + 1) * (w + 1) + (x1 + 1)] - sat[y0 * (w + 1) + (x1 + 1)]
    - sat[(y1 + 1) * (w + 1) + x0] + sat[y0 * (w + 1) + x0];
  return sum / Math.max(area, 1);
}

export function otsu(gray) {
  const hist = new Float64Array(256);
  for (let i = 0; i < gray.length; i++) hist[clamp(gray[i], 0, 255) | 0]++;
  const total = gray.length;
  let sum = 0;
  for (let i = 0; i < 256; i++) sum += i * hist[i];
  let sumB = 0, wB = 0, best = 0, thr = 128;
  for (let i = 0; i < 256; i++) {
    wB += hist[i];
    if (!wB) continue;
    const wF = total - wB;
    if (!wF) break;
    sumB += i * hist[i];
    const mB = sumB / wB;
    const mF = (sum - sumB) / wF;
    const between = wB * wF * (mB - mF) * (mB - mF);
    if (between > best) {
      best = between;
      thr = i;
    }
  }
  return thr;
}

function sobel(gray, w, h) {
  const mag = new Float32Array(w * h);
  const dir = new Float32Array(w * h);
  for (let y = 1; y < h - 1; y++) {
    for (let x = 1; x < w - 1; x++) {
      const i = y * w + x;
      const gx = -gray[i - w - 1] - 2 * gray[i - 1] - gray[i + w - 1]
        + gray[i - w + 1] + 2 * gray[i + 1] + gray[i + w + 1];
      const gy = -gray[i - w - 1] - 2 * gray[i - w] - gray[i - w + 1]
        + gray[i + w - 1] + 2 * gray[i + w] + gray[i + w + 1];
      mag[i] = Math.hypot(gx, gy);
      dir[i] = Math.atan2(gy, gx);
    }
  }
  return { mag, dir };
}

function percentile(arr, p) {
  const sorted = Array.from(arr).sort((a, b) => a - b);
  return sorted[clamp(Math.floor(sorted.length * p), 0, sorted.length - 1)] || 0;
}

function connectedComponents(mask, w, h, minSize) {
  const labels = new Int32Array(w * h).fill(-1);
  const comps = [];
  const stack = new Int32Array(w * h);
  let label = 0;
  for (let start = 0; start < w * h; start++) {
    if (!mask[start] || labels[start] !== -1) continue;
    let sp = 0;
    stack[sp++] = start;
    labels[start] = label;
    const pixels = [];
    let minX = w, minY = h, maxX = 0, maxY = 0;
    while (sp > 0) {
      const idx = stack[--sp];
      const x = idx % w;
      const y = (idx / w) | 0;
      pixels.push(idx);
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
      for (let dy = -1; dy <= 1; dy++) {
        for (let dx = -1; dx <= 1; dx++) {
          if (!dx && !dy) continue;
          const nx = x + dx, ny = y + dy;
          if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
          const nIdx = ny * w + nx;
          if (mask[nIdx] && labels[nIdx] === -1) {
            labels[nIdx] = label;
            stack[sp++] = nIdx;
          }
        }
      }
    }
    if (pixels.length >= minSize) {
      comps.push({ label, pixels, size: pixels.length, minX, minY, maxX, maxY });
    }
    label++;
  }
  return comps;
}

function convexHull(points) {
  if (points.length < 3) return points;
  const pts = [...points].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const cross = (o, a, b) => (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
  const lower = [];
  for (const p of pts) {
    while (lower.length >= 2 && cross(lower[lower.length - 2], lower[lower.length - 1], p) <= 0) lower.pop();
    lower.push(p);
  }
  const upper = [];
  for (let i = pts.length - 1; i >= 0; i--) {
    const p = pts[i];
    while (upper.length >= 2 && cross(upper[upper.length - 2], upper[upper.length - 1], p) <= 0) upper.pop();
    upper.push(p);
  }
  lower.pop();
  upper.pop();
  return lower.concat(upper);
}

export function minAreaQuad(points) {
  const hull = convexHull(points);
  if (hull.length < 3) return null;
  let best = null;
  for (let i = 0; i < hull.length; i++) {
    const a = hull[i];
    const b = hull[(i + 1) % hull.length];
    const ang = Math.atan2(b[1] - a[1], b[0] - a[0]);
    const cos = Math.cos(-ang);
    const sin = Math.sin(-ang);
    let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
    for (const p of hull) {
      const x = p[0] * cos - p[1] * sin;
      const y = p[0] * sin + p[1] * cos;
      minX = Math.min(minX, x);
      maxX = Math.max(maxX, x);
      minY = Math.min(minY, y);
      maxY = Math.max(maxY, y);
    }
    const area = (maxX - minX) * (maxY - minY);
    if (!best || area < best.area) {
      const corners = [[minX, minY], [maxX, minY], [maxX, maxY], [minX, maxY]].map(([x, y]) => {
        const rx = x * cos + y * sin;
        const ry = -x * sin + y * cos;
        return [rx, ry];
      });
      best = { area, corners };
    }
  }
  return best;
}

function brightComponentQuad(gray, w, h, sat) {
  const thr = Math.max(otsu(gray), 0) * 0.82;
  const mean = gray.reduce((s, v) => s + v, 0) / gray.length;
  const mask = new Uint8Array(w * h);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const i = y * w + x;
      const local = boxMean(sat, w, h, x, y, Math.max(3, (w * 0.05) | 0));
      const v = gray[i];
      if (v > thr && v > mean * 1.02 && v > local * 0.94) mask[i] = 1;
    }
  }
  const comps = connectedComponents(mask, w, h, Math.max(24, (w * h * 0.01) | 0));
  const candidates = [];
  for (const c of comps) {
    const pixels = c.pixels.map((idx) => [idx % w, (idx / w) | 0]);
    const rect = minAreaQuad(pixels);
    if (rect) candidates.push({ quad: rect.corners, size: c.size, area: rect.area });
  }
  return candidates;
}

function houghQuad(gray, w, h, mag) {
  const thr = percentile(mag, 0.9);
  const angleBins = 72;
  const accum = new Map();
  const edges = [];
  for (let y = 1; y < h - 1; y++) {
    for (let x = 1; x < w - 1; x++) {
      const i = y * w + x;
      if (mag[i] < thr || thr < 12) continue;
      edges.push(i);
      const theta = Math.atan2(y - h / 2, x - w / 2);
      const bin = ((Math.round((theta / Math.PI) * angleBins) % angleBins) + angleBins) % angleBins;
      const key = bin;
      accum.set(key, (accum.get(key) || 0) + 1);
    }
  }
  if (edges.length < 20) return [];
  const sortedBins = [...accum.entries()].sort((a, b) => b[1] - a[1]);
  const pickLine = (bins, nearVertical) => {
    let best = null;
    for (const [bin] of bins.slice(0, 14)) {
      const theta = (bin / angleBins) * Math.PI;
      if (nearVertical !== Math.abs(Math.cos(theta)) < 0.5) continue;
      const pts = edges.map((i) => [i % w, (i / w) | 0]).filter((p) => {
        const t = Math.atan2(p[1] - h / 2, p[0] - w / 2);
        const b2 = ((Math.round((t / Math.PI) * angleBins) % angleBins) + angleBins) % angleBins;
        return b2 === bin;
      });
      if (pts.length < 12) continue;
      const mean = pts.reduce((s, p) => [s[0] + p[0], s[1] + p[1]], [0, 0]).map((v) => v / pts.length);
      let vx = 0, vy = 0;
      for (const p of pts) {
        vx += (p[0] - mean[0]) ** 2;
        vy += (p[1] - mean[1]) ** 2;
      }
      const dir = vx >= vy ? [1, 0] : [0, 1];
      const line = { p: mean, d: dir, support: pts.length };
      if (!best || line.support > best.support) best = line;
    }
    return best;
  };
  const verticals = sortedBins.filter(([bin]) => Math.abs(Math.cos((bin / angleBins) * Math.PI)) >= 0.5);
  const horizontals = sortedBins.filter(([bin]) => Math.abs(Math.cos((bin / angleBins) * Math.PI)) < 0.5);
  const left = pickLine(verticals, true);
  const right = pickLine([...verticals].reverse(), true);
  const top = pickLine(horizontals, false);
  const bottom = pickLine([...horizontals].reverse(), false);
  if (!left || !right || !top || !bottom || left === right || top === bottom) return [];
  const at = (line, other) => {
    const p1 = line.p;
    const p2 = [line.p[0] + line.d[0], line.p[1] + line.d[1]];
    return lineIntersection(p1, p2, other.p, [other.p[0] + other.d[0], other.p[1] + other.d[1]]);
  };
  const corners = [at(top, left), at(top, right), at(bottom, right), at(bottom, left)].filter(Boolean).map(([x, y]) => [x, y]);
  if (corners.length !== 4 || !isConvex(orderQuad(corners))) return [];
  return [{ quad: corners, size: edges.length, area: polygonArea(corners) }];
}

export function scoreQuad(quad, ctx) {
  const { gray, w, h, sat, mag } = ctx;
  const q = orderQuad(quad);
  const area = polygonArea(q);
  const frac = area / (w * h);
  if (frac < 0.05 || frac > 0.985) return { score: 0, frac };
  const { score: quality, rectangularity } = quadQuality(q);
  let insideSum = 0, insideN = 0, outsideSum = 0, outsideN = 0;
  const step = Math.max(1, Math.floor(Math.min(w, h) / 40));
  for (let y = 0; y < h; y += step) {
    for (let x = 0; x < w; x += step) {
      const inQ = pointInPolygon(q, x, y);
      const v = gray[y * w + x];
      if (inQ) { insideSum += v; insideN++; } else { outsideSum += v; outsideN++; }
    }
  }
  const inside = insideSum / Math.max(insideN, 1);
  const outside = outsideSum / Math.max(outsideN, 1);
  const contrast = clamp((inside - outside) / 60, 0, 1);
  const edgeHit = q.map((p, i) => {
    const n = q[(i + 1) % 4];
    const samples = 30;
    let hits = 0;
    for (let s = 0; s <= samples; s++) {
      const x = Math.round(p[0] + (n[0] - p[0]) * (s / samples));
      const y = Math.round(p[1] + (n[1] - p[1]) * (s / samples));
      let peak = 0;
      for (let dy = -1; dy <= 1; dy++) {
        for (let dx = -1; dx <= 1; dx++) {
          const xx = clamp(x + dx, 0, w - 1);
          const yy = clamp(y + dy, 0, h - 1);
          peak = Math.max(peak, mag[yy * w + xx]);
        }
      }
      if (peak > 22) hits++;
    }
    return hits / (samples + 1);
  });
  const edgeScore = edgeHit.reduce((s, v) => s + v, 0) / 4;
  const shapeScore = clamp(quality, 0, 1);
  const areaScore = clamp(1 - Math.abs(frac - 0.45) / 0.5, 0, 1);
  const rectangularBonus = clamp((rectangularity - 0.6) / 0.4, 0, 1);
  const score = edgeScore * 0.34 + shapeScore * 0.24 + contrast * 0.16 + areaScore * 0.16 + rectangularBonus * 0.1;
  return { score, frac, inside, outside, contrast, edgeScore };
}

export function refineCorners(quad, ctx, search = 0.035) {
  const { mag, w, h } = ctx;
  const q = orderQuad(quad);
  const span = Math.min(w, h) * search;
  const refined = q.map(([cx, cy]) => {
    let best = [cx, cy];
    let bestScore = -1;
    for (let dy = -span; dy <= span; dy += 1) {
      for (let dx = -span; dx <= span; dx += 1) {
        const x = clamp(cx + dx, 1, w - 2);
        const y = clamp(cy + dy, 1, h - 2);
        let s = 0;
        for (let a = -1; a <= 1; a++) {
          for (let b = -1; b <= 1; b++) s += mag[Math.round(y + a) * w + Math.round(x + b)] || 0;
        }
        s /= (1 + Math.hypot(dx, dy) / span);
        if (s > bestScore) {
          bestScore = s;
          best = [x, y];
        }
      }
    }
    return best;
  });
  return refined;
}

export class BoardDetector {
  constructor(options = {}) {
    this.maxDim = options.maxDim || 256;
  }

  analyze(image) {
    const { gray, width: w, height: h } = toGray(image, this.maxDim);
    const sat = integral(gray, w, h);
    const { mag, dir } = sobel(gray, w, h);
    const ctx = { gray, w, h, sat, mag, dir };
    const candidates = [...brightComponentQuad(gray, w, h, sat), ...houghQuad(gray, w, h, mag)];
    const scored = candidates
      .map((c) => {
        const ordered = orderQuad(c.quad.map(([x, y]) => [x * (image.width / w), y * (image.height / h)]));
        const local = c.quad;
        const s = scoreQuad(local, ctx);
        return { quad: ordered, ...s, source: c };
      })
      .filter((c) => c.score > 0)
      .sort((a, b) => b.score - a.score);
    if (!scored.length) return { found: false, quad: null, score: 0, candidates: [] };
    const best = scored[0];
    const refined = refineCorners(
      best.quad.map(([x, y]) => [x * (w / image.width), y * (h / image.height)]),
      ctx,
    ).map(([x, y]) => [clamp(x * (image.width / w), 0, image.width - 1), clamp(y * (image.height / h), 0, image.height - 1)]);
    const refinedScore = scoreQuad(
      refined.map(([x, y]) => [x * (w / image.width), y * (h / image.height)]),
      ctx,
    );
    const finalQuad = refinedScore.score >= best.score ? refined : best.quad;
    return {
      found: true,
      quad: finalQuad,
      score: Math.max(refinedScore.score, best.score),
      quality: quadQuality(finalQuad),
      refined: refinedScore.score >= best.score,
      candidates: scored.slice(0, 3).map((c) => ({ quad: c.quad, score: c.score })),
    };
  }

  snapPoint(image, x, y) {
    const { gray, width: w, height: h } = toGray(image, this.maxDim);
    const { mag } = sobel(gray, w, h);
    const sx = (x * w) / image.width;
    const sy = (y * h) / image.height;
    let best = [sx, sy];
    let bestScore = -1;
    const r = 6;
    for (let dy = -r; dy <= r; dy++) {
      for (let dx = -r; dx <= r; dx++) {
        const px = clamp(Math.round(sx + dx), 1, w - 2);
        const py = clamp(Math.round(sy + dy), 1, h - 2);
        const s = mag[py * w + px];
        if (s > bestScore) {
          bestScore = s;
          best = [px, py];
        }
      }
    }
    return [(best[0] * image.width) / w, (best[1] * image.height) / h];
  }
}

export function quadFromMask(image, options = {}) {
  const maxDim = options.maxDim || 256;
  const { gray, width: w, height: h } = toGray(image, maxDim);
  const sat = integral(gray, w, h);
  const quad = brightComponentQuad(gray, w, h, sat)[0];
  return quad ? orderQuad(quad.quad.map(([x, y]) => [x * (image.width / w), y * (image.height / h)])) : null;
}

export { connectedComponents, percentile, pointLineDistance, polygonCentroid, dist };
