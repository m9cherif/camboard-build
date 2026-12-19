import {
  clamp, orderQuad, polygonArea, quadQuality, pointInPolygon, lineIntersection,
  polygonCentroid, isConvex, dist, pointLineDistance,
} from './geometry.js?v=0.4.18';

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
  const thr = Math.max(otsu(gray), 1) * 0.56;
  const mean = gray.reduce((s, v) => s + v, 0) / gray.length;
  const mask = new Uint8Array(w * h);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const i = y * w + x;
      const local = boxMean(sat, w, h, x, y, Math.max(3, (w * 0.05) | 0));
      const v = gray[i];
      if (v > thr && v > mean * 0.55 && v > local * 0.82) mask[i] = 1;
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

function morphMask(mask, w, h, r, dilate) {
  const tmp = new Uint8Array(w * h);
  const out = new Uint8Array(w * h);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      let v = dilate ? 0 : 1;
      for (let dx = -r; dx <= r; dx++) {
        const xx = clamp(x + dx, 0, w - 1);
        const m = mask[y * w + xx];
        if (dilate && m) { v = 1; break; }
        if (!dilate && !m) { v = 0; break; }
      }
      tmp[y * w + x] = v;
    }
  }
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      let v = dilate ? 0 : 1;
      for (let dy = -r; dy <= r; dy++) {
        const yy = clamp(y + dy, 0, h - 1);
        const m = tmp[yy * w + x];
        if (dilate && m) { v = 1; break; }
        if (!dilate && !m) { v = 0; break; }
      }
      out[y * w + x] = v;
    }
  }
  return out;
}

function maskQuads(gray, w, h) {
  const otsuThr = otsu(gray);
  const minSize = Math.max(20, (w * h * 0.004) | 0);
  const candidates = [];
  for (const polarity of ['bright', 'dark']) {
    const thresholds = polarity === 'bright'
      ? [otsuThr, Math.max(24, Math.round(otsuThr * 0.56))]
      : [otsuThr, Math.min(231, Math.round(otsuThr + (255 - otsuThr) * 0.44))];
    for (const thr of thresholds) {
      const raw = new Uint8Array(w * h);
      let total = 0;
      for (let i = 0; i < gray.length; i++) {
        const on = polarity === 'bright' ? gray[i] > thr : gray[i] < thr;
        if (on) { raw[i] = 1; total++; }
      }
      if (total < minSize) continue;
      const mask = morphMask(morphMask(raw, w, h, 1, true), w, h, 1, false);
      const comps = connectedComponents(mask, w, h, minSize).sort((a, b) => b.size - a.size);
      for (const c of comps.slice(0, 8)) {
        const pixels = c.pixels.map((idx) => [idx % w, (idx / w) | 0]);
        const rect = minAreaQuad(pixels);
        if (rect) candidates.push({ quad: rect.corners, size: c.size, area: rect.area, source: `mask-${polarity}` });
      }
    }
  }
  return candidates;
}

function angleDistance(a, b) {
  const norm = (v) => ((v % Math.PI) + Math.PI) % Math.PI;
  const d = Math.abs(norm(a) - norm(b));
  return Math.min(d, Math.PI - d);
}

function edgeLineQuads(w, h, mag, dir) {
  const DEG = Math.PI / 90;
  const T = 90;
  const diag = Math.hypot(w, h);
  const BW = 3;
  const RB = Math.ceil((2 * diag) / BW) + 1;
  const acc = new Float32Array(T * RB);
  const edgeThr = Math.max(14, percentile(mag, 0.78));
  const edgePoints = [];
  let edges = 0;
  for (let y = 1; y < h - 1; y++) {
    for (let x = 1; x < w - 1; x++) {
      const i = y * w + x;
      if (mag[i] < edgeThr) continue;
      edges++;
      let a = dir[i] % Math.PI;
      if (a < 0) a += Math.PI;
      edgePoints.push([x, y, a]);
      const centerT = Math.round(a / DEG);
      const rho = x * Math.cos(a) + y * Math.sin(a);
      const centerB = Math.max(0, Math.min(RB - 1, Math.round((rho + diag) / BW)));
      for (let dth = -1; dth <= 1; dth++) {
        const tb = ((centerT + dth) % T + T) % T;
        const tw = dth === 0 ? 1 : 0.6;
        for (let db = -1; db <= 1; db++) {
          const rb = Math.max(0, Math.min(RB - 1, centerB + db));
          acc[tb * RB + rb] += tw * (db === 0 ? 1 : 0.7);
        }
      }
    }
  }
  if (edges < 30) return [];
  const peaks = [];
  for (let tb = 0; tb < T; tb++) {
    for (let rb = 0; rb < RB; rb++) {
      const n = acc[tb * RB + rb];
      if (n < 10) continue;
      peaks.push({ tb, rb, n });
    }
  }
  peaks.sort((a, b) => b.n - a.n);
  const separated = [];
  for (const p of peaks) {
    if (separated.some((q) => {
      const dt = Math.min(Math.abs(p.tb - q.tb), T - Math.abs(p.tb - q.tb));
      return dt <= 2 && Math.abs(p.rb - q.rb) <= 2;
    })) continue;
    separated.push(p);
    if (separated.length >= 90) break;
  }
  const toLine = (p) => {
    const a = p.tb * DEG;
    const rho = p.rb * BW - diag;
    return { a, p: [rho * Math.cos(a), rho * Math.sin(a)], n: p.n };
  };
  const fitLine = (line) => {
    let fit = { a: line.a, p: line.p, n: line.n };
    for (let pass = 0; pass < 2; pass++) {
      const nx = Math.cos(fit.a), ny = Math.sin(fit.a);
      const tol = pass === 0 ? Math.max(2.5, BW * 1.2) : 1.8;
      let sx = 0, sy = 0, sxx = 0, sxy = 0, syy = 0, count = 0;
      for (const [x, y, pa] of edgePoints) {
        const dx = x - fit.p[0], dy = y - fit.p[1];
        if (Math.abs(dx * nx + dy * ny) > tol) continue;
        if (angleDistance(pa, fit.a) > 0.34) continue;
        sx += x; sy += y; sxx += x * x; sxy += x * y; syy += y * y; count++;
      }
      if (count < 8) break;
      const mx = sx / count, my = sy / count;
      const vx = sxx / count - mx * mx;
      const vxy = sxy / count - mx * my;
      const vy = syy / count - my * my;
      if (vx + vy < 1) break;
      const tangent = 0.5 * Math.atan2(2 * vxy, vx - vy);
      fit = { a: tangent + Math.PI / 2, p: [mx, my], n: line.n };
    }
    return fit;
  };
  const lines = separated.map((p) => fitLine(toLine(p)));
  const horiz = lines.filter((l) => angleDistance(l.a, Math.PI / 2) <= 0.48).slice(0, 12);
  const vert = lines.filter((l) => angleDistance(l.a, 0) <= 0.48).slice(0, 12);
  const candidates = [];
  const addQuad = (cornerList, support) => {
    if (cornerList.some((c) => !c || !Number.isFinite(c[0]) || !Number.isFinite(c[1]))) return;
    const corners = orderQuad(cornerList);
    if (!isConvex(corners)) return;
    const area = polygonArea(corners);
    const frac = area / (w * h);
    if (frac < 0.04 || frac > 0.995) return;
    const outside = corners.some(([x, y]) => x < -w * 0.15 || y < -h * 0.15 || x > w * 1.15 || y > h * 1.15);
    if (outside) return;
    candidates.push({ quad: corners, size: support, area, source: 'edges' });
  };
  const intersect = (l1, l2) => {
    const d1 = [-Math.sin(l1.a), Math.cos(l1.a)];
    const d2 = [-Math.sin(l2.a), Math.cos(l2.a)];
    return lineIntersection(l1.p, [l1.p[0] + d1[0], l1.p[1] + d1[1]], l2.p, [l2.p[0] + d2[0], l2.p[1] + d2[1]]);
  };
  for (let hi = 0; hi < horiz.length; hi++) {
    for (let hj = hi + 1; hj < horiz.length; hj++) {
      const h1 = horiz[hi], h2 = horiz[hj];
      if (angleDistance(h1.a, h2.a) > 0.32) continue;
      for (let vi = 0; vi < vert.length; vi++) {
        for (let vj = vi + 1; vj < vert.length; vj++) {
          const v1 = vert[vi], v2 = vert[vj];
          if (angleDistance(v1.a, v2.a) > 0.32) continue;
          if (Math.abs(angleDistance(h1.a, v1.a) - Math.PI / 2) > 0.35) continue;
          if (Math.abs(angleDistance(h2.a, v2.a) - Math.PI / 2) > 0.35) continue;
          const corners = [intersect(h1, v1), intersect(h1, v2), intersect(h2, v2), intersect(h2, v1)].filter(Boolean);
          if (corners.length === 4) addQuad(corners, h1.n + h2.n + v1.n + v2.n);
        }
      }
    }
  }
  candidates.sort((a, b) => b.size - a.size);
  return candidates.slice(0, 512);
}

export function scoreQuad(quad, ctx) {
  const { gray, w, h, sat, mag } = ctx;
  const q = orderQuad(quad);
  const area = polygonArea(q);
  const frac = area / (w * h);
  if (frac < 0.05 || frac > 0.94) return { score: 0, frac, ringScore: 0 };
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
  const outside = outsideN ? outsideSum / outsideN : inside;
  const outsideReliable = outsideN >= Math.max(8, (insideN + outsideN) * 0.03);
  const contrast = outsideReliable ? clamp(Math.abs(inside - outside) / 55, 0, 1) : 0;

  const cx = q.reduce((sum, p) => sum + p[0], 0) / 4;
  const cy = q.reduce((sum, p) => sum + p[1], 0) / 4;
  const offset = clamp(Math.round(Math.min(w, h) * 0.018), 2, 5);
  const sideScores = [];
  for (let e = 0; e < 4; e++) {
    const a = q[e];
    const b = q[(e + 1) % 4];
    const dx = b[0] - a[0], dy = b[1] - a[1];
    const len = Math.hypot(dx, dy) || 1;
    let nx = dy / len, ny = -dx / len;
    if ((((a[0] + b[0]) / 2) - cx) * nx + (((a[1] + b[1]) / 2) - cy) * ny < 0) { nx = -nx; ny = -ny; }
    const diffs = [];
    const samples = 24;
    for (let s = 0; s < samples; s++) {
      const t = 0.12 + (0.76 * (s + 0.5)) / samples;
      const px = a[0] + dx * t;
      const py = a[1] + dy * t;
      const inX = Math.round(px - nx * offset);
      const inY = Math.round(py - ny * offset);
      const outX = Math.round(px + nx * offset);
      const outY = Math.round(py + ny * offset);
      if (inX < 0 || inY < 0 || inX >= w || inY >= h || outX < 0 || outY < 0 || outX >= w || outY >= h) continue;
      diffs.push(Math.abs(gray[inY * w + inX] - gray[outY * w + outX]));
    }
    if (!diffs.length) { sideScores.push(0); continue; }
    diffs.sort((x, y) => x - y);
    const med = diffs[Math.floor(diffs.length * 0.5)];
    sideScores.push(clamp(med / 48, 0, 1));
  }
  const ringMean = sideScores.reduce((s, v) => s + v, 0) / 4;
  const sortedSides = [...sideScores].sort((a, b) => a - b);
  const ringScore = ringMean * 0.55 + ((sortedSides[0] + sortedSides[1]) / 2) * 0.45;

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
  const areaScore = clamp(frac / 0.32, 0, 1) * clamp((0.95 - frac) / 0.09, 0, 1);
  const rectangularBonus = clamp((rectangularity - 0.6) / 0.4, 0, 1);
  const nearFrame = q.some(([x, y]) => x <= 1.5 || y <= 1.5 || x >= w - 2.5 || y >= h - 2.5);
  const framePenalty = nearFrame ? 0.72 : 1;
  const score = (ringScore * 0.28 + edgeScore * 0.2 + shapeScore * 0.22
    + contrast * 0.12 + areaScore * 0.1 + rectangularBonus * 0.08) * framePenalty;
  return { score, frac, inside, outside, contrast, ringScore, edgeScore, shapeScore, rectangularity };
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
    const candidates = [...brightComponentQuad(gray, w, h, sat), ...maskQuads(gray, w, h), ...edgeLineQuads(w, h, mag, dir), ...houghQuad(gray, w, h, mag)];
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
    const containmentRatio = (outer, inner) => {
      const xs = inner.map((p) => p[0]);
      const ys = inner.map((p) => p[1]);
      const minX = Math.min(...xs), maxX = Math.max(...xs);
      const minY = Math.min(...ys), maxY = Math.max(...ys);
      const steps = 16;
      let insideInner = 0, insideOuter = 0;
      for (let iy = 0; iy < steps; iy++) {
        for (let ix = 0; ix < steps; ix++) {
          const x = minX + ((ix + 0.5) / steps) * (maxX - minX);
          const y = minY + ((iy + 0.5) / steps) * (maxY - minY);
          if (!pointInPolygon(inner, x, y)) continue;
          insideInner++;
          if (pointInPolygon(outer, x, y)) insideOuter++;
        }
      }
      return insideInner ? insideOuter / insideInner : 0;
    };
    let best = scored[0];
    const bestArea = polygonArea(best.quad);
    let outerArea = bestArea;
    let outerChoice = null;
    for (const candidate of scored.slice(1)) {
      const area = polygonArea(candidate.quad);
      if (area < bestArea * 1.12 || area <= outerArea) continue;
      if (candidate.frac > 0.92) continue;
      if (candidate.shapeScore < 0.6 || candidate.edgeScore < Math.max(0.24, best.edgeScore * 0.52)) continue;
      if ((candidate.ringScore || 0) < 0.22) continue;
      if (candidate.score < best.score * 0.7) continue;
      if (containmentRatio(candidate.quad, best.quad) < 0.92) continue;
      outerChoice = candidate;
      outerArea = area;
    }
    if (outerChoice) best = outerChoice;
    const refined = refineCorners(
      best.quad.map(([x, y]) => [x * (w / image.width), y * (h / image.height)]),
      ctx,
    ).map(([x, y]) => [clamp(x * (image.width / w), 0, image.width - 1), clamp(y * (image.height / h), 0, image.height - 1)]);
    const refinedScore = scoreQuad(
      refined.map(([x, y]) => [x * (w / image.width), y * (h / image.height)]),
      ctx,
    );
    const finalQuad = refinedScore.score >= best.score && isConvex(refined) ? refined : best.quad;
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
