import test from 'node:test';
import assert from 'node:assert/strict';
import { BoardDetector, otsu, toGray } from '../js/detector.js';
import { orderQuad } from '../js/geometry.js';

function synthBoard({ width = 240, height = 180, quad = [[40, 30], [200, 26], [210, 150], [30, 156]], bg = 35, fg = 245 }) {
  const data = new Uint8ClampedArray(width * height * 4);
  const ordered = orderQuad(quad);
  const inside = (x, y) => {
    let c = false;
    for (let i = 0, j = 3; i < 4; j = i++) {
      const [xi, yi] = ordered[i];
      const [xj, yj] = ordered[j];
      if (((yi > y) !== (yj > y)) && x < ((xj - xi) * (y - yi)) / (yj - yi + 1e-9) + xi) c = !c;
    }
    return c;
  };
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const v = inside(x, y) ? fg : bg;
      const i = (y * width + x) * 4;
      data[i] = v; data[i + 1] = v; data[i + 2] = v; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('otsu separates bimodal histogram', () => {
  const gray = new Float32Array(200).fill(30);
  for (let i = 100; i < 200; i++) gray[i] = 220;
  const thr = otsu(gray);
  assert.ok(thr >= 30 && thr < 220);
});

test('toGray reduces dimensions', () => {
  const image = synthBoard({ width: 800, height: 600 });
  const { gray, width, height } = toGray(image, 200);
  assert.ok(width <= 200 && height <= 200);
  assert.equal(gray.length, width * height);
});

test('BoardDetector finds a bright projected board', () => {
  const truth = [[40, 30], [200, 26], [210, 150], [30, 156]];
  const image = synthBoard({ quad: truth });
  const result = new BoardDetector().analyze(image);
  assert.ok(result.found, 'board should be found');
  assert.ok(result.score > 0.4, `score too low: ${result.score}`);
  const expected = orderQuad(truth);
  const actual = orderQuad(result.quad);
  actual.forEach(([x, y], i) => {
    assert.ok(Math.hypot(x - expected[i][0], y - expected[i][1]) < 16, `corner ${i} off by ${Math.hypot(x - expected[i][0], y - expected[i][1])}`);
  });
});

test('BoardDetector reports nothing on blank frames', () => {
  const image = synthBoard({ quad: [[0, 0], [0, 0], [0, 0], [0, 0]], bg: 120, fg: 121 });
  const result = new BoardDetector().analyze(image);
  assert.ok(!result.found || result.score < 0.9);
});

function synthScene({ width = 480, height = 270, quad, dark = false }) {
  const data = new Uint8ClampedArray(width * height * 4);
  const ordered = orderQuad(quad);
  const cx = ordered.reduce((s, p) => s + p[0], 0) / 4;
  const cy = ordered.reduce((s, p) => s + p[1], 0) / 4;
  const inner = ordered.map(([x, y]) => [cx + (x - cx) * 0.92, cy + (y - cy) * 0.88]);
  const inside = (x, y, q) => {
    let c = false;
    for (let i = 0, j = 3; i < 4; j = i++) {
      const [xi, yi] = q[i];
      const [xj, yj] = q[j];
      if (((yi > y) !== (yj > y)) && x < ((xj - xi) * (y - yi)) / (yj - yi + 1e-9) + xi) c = !c;
    }
    return c;
  };
  let seed = 7;
  const rnd = () => ((seed = (seed * 1664525 + 1013904223) >>> 0) / 4294967296);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      let v = (dark ? 185 : 55) + (x / width) * 28 - (y / height) * 22 + (rnd() - 0.5) * 18;
      if (inside(x, y, ordered)) {
        if (!inside(x, y, inner)) {
          v = dark ? 90 : 24;
        } else {
          v = dark ? 38 : 224;
          if (((x * 7 + y * 3) | 0) % 23 === 0) v -= 65;
          if (x > width * 0.12 && x < width * 0.42 && y > height * 0.35 && y < height * 0.8) v -= 115;
          if (y < height * 0.14) v -= 40;
          v += (rnd() - 0.5) * 20;
        }
      }
      v = Math.max(0, Math.min(255, v));
      const i = (y * width + x) * 4;
      data[i] = v; data[i + 1] = v; data[i + 2] = v; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('BoardDetector finds a busy screen with bezel and UI patterns', () => {
  const truth = [[90, 40], [380, 52], [360, 235], [60, 220]];
  const result = new BoardDetector().analyze(synthScene({ quad: truth }));
  assert.ok(result.found, 'busy bright screen should be found');
  const expected = orderQuad(truth);
  const actual = orderQuad(result.quad);
  const center = actual.reduce((s, p) => [s[0] + p[0] / 4, s[1] + p[1] / 4], [0, 0]);
  const truthCenter = expected.reduce((s, p) => [s[0] + p[0] / 4, s[1] + p[1] / 4], [0, 0]);
  assert.ok(Math.hypot(center[0] - truthCenter[0], center[1] - truthCenter[1]) < 25);
});

test('BoardDetector finds a dark screen on a light wall', () => {
  const truth = [[100, 45], [390, 55], [370, 225], [70, 215]];
  const result = new BoardDetector().analyze(synthScene({ quad: truth, dark: true }));
  assert.ok(result.found, 'dark screen should be found');
  const expected = orderQuad(truth);
  const actual = orderQuad(result.quad);
  const center = actual.reduce((s, p) => [s[0] + p[0] / 4, s[1] + p[1] / 4], [0, 0]);
  const truthCenter = expected.reduce((s, p) => [s[0] + p[0] / 4, s[1] + p[1] / 4], [0, 0]);
  assert.ok(Math.hypot(center[0] - truthCenter[0], center[1] - truthCenter[1]) < 25);
});

test('BoardDetector handles a screen that nearly fills the frame', () => {
  const truth = [[8, 6], [472, 8], [470, 262], [10, 260]];
  const result = new BoardDetector().analyze(synthScene({ width: 480, height: 270, quad: truth }));
  assert.ok(result.found, 'near-full-frame screen should be found');
});

function synthNestedScreen({ width = 480, height = 270, outer = [[36, 24], [444, 30], [438, 240], [42, 234]], inner = [[124, 62], [388, 68], [382, 196], [130, 190]] }) {
  const data = new Uint8ClampedArray(width * height * 4);
  const o = orderQuad(outer);
  const win = orderQuad(inner);
  const inPoly = (x, y, q) => {
    let c = false;
    for (let i = 0, j = 3; i < 4; j = i++) {
      const [xi, yi] = q[i];
      const [xj, yj] = q[j];
      if (((yi > y) !== (yj > y)) && x < ((xj - xi) * (y - yi)) / (yj - yi + 1e-9) + xi) c = !c;
    }
    return c;
  };
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      let color = [116, 112, 108];
      if (y > 234) color = [28, 29, 33];
      if (inPoly(x, y, o)) color = [58, 66, 78];
      if (inPoly(x, y, win)) {
        color = [240, 242, 246];
        if (y < 80) color = [52, 92, 160];
        if (x > 138 && x < 372 && y > 98 && y < 184 && y % 16 >= 6 && y % 16 <= 9) color = [120, 128, 140];
      }
      const i = (y * width + x) * 4;
      data[i] = color[0]; data[i + 1] = color[1]; data[i + 2] = color[2]; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('BoardDetector prefers the outer laptop screen over a bright inner window', () => {
  const outer = [[36, 24], [444, 30], [438, 240], [42, 234]];
  const result = new BoardDetector().analyze(synthNestedScreen({ outer }));
  assert.ok(result.found);
  const expected = orderQuad(outer);
  const actual = orderQuad(result.quad);
  actual.forEach(([x, y], i) => {
    assert.ok(Math.hypot(x - expected[i][0], y - expected[i][1]) < 24, `corner ${i} matched inner window: ${x},${y}`);
  });
});

function synthLightLaptopPage({ width = 480, height = 270, outer = [[30, 20], [450, 26], [444, 246], [36, 240]], inner = [[70, 55], [410, 60], [405, 210], [75, 205]] }) {
  const data = new Uint8ClampedArray(width * height * 4);
  const o = orderQuad(outer);
  const win = orderQuad(inner);
  const inPoly = (x, y, q) => {
    let c = false;
    for (let i = 0, j = 3; i < 4; j = i++) {
      const [xi, yi] = q[i];
      const [xj, yj] = q[j];
      if (((yi > y) !== (yj > y)) && x < ((xj - xi) * (y - yi)) / (yj - yi + 1e-9) + xi) c = !c;
    }
    return c;
  };
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      let color = [78, 78, 78];
      if (inPoly(x, y, o)) color = [232, 232, 232];
      if (inPoly(x, y, o) && y < 50) color = [244, 244, 244];
      if (inPoly(x, y, o) && y > 225) color = [34, 34, 34];
      if (inPoly(x, y, win)) color = [252, 252, 252];
      if (inPoly(x, y, win) && x > 90 && x < 400 && y > 90 && y < 170 && ((x * 3 + y * 5) | 0) % 17 === 0) color = [120, 120, 120];
      const i = (y * width + x) * 4;
      data[i] = color[0]; data[i + 1] = color[1]; data[i + 2] = color[2]; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('BoardDetector detects the full light laptop screen instead of its white page', () => {
  const outer = [[30, 20], [450, 26], [444, 246], [36, 240]];
  const result = new BoardDetector().analyze(synthLightLaptopPage({ outer }));
  assert.ok(result.found);
  const expected = orderQuad(outer);
  const actual = orderQuad(result.quad);
  actual.forEach(([x, y], i) => {
    assert.ok(Math.hypot(x - expected[i][0], y - expected[i][1]) < 24, `corner ${i} matched a page edge instead of the screen: ${x},${y}`);
  });
});

function synthLaptopUiScene({ width = 480, height = 270, screen = [[38, 22], [444, 26], [438, 246], [42, 242]] }) {
  const data = new Uint8ClampedArray(width * height * 4);
  const o = orderQuad(screen);
  let seed = 11;
  const rnd = () => ((seed = (seed * 1664525 + 1013904223) >>> 0) / 4294967296);
  const inPoly = (x, y, q) => {
    let c = false;
    for (let i = 0, j = 3; i < 4; j = i++) {
      const [xi, yi] = q[i];
      const [xj, yj] = q[j];
      if (((yi > y) !== (yj > y)) && x < ((xj - xi) * (y - yi)) / (yj - yi + 1e-9) + xi) c = !c;
    }
    return c;
  };
  const cx = o.reduce((sum, p) => sum + p[0], 0) / 4;
  const cy = o.reduce((sum, p) => sum + p[1], 0) / 4;
  const inner = o.map(([x, y]) => [cx + (x - cx) * 0.95, cy + (y - cy) * 0.93]);
  const bezel = o.map(([x, y]) => [cx + (x - cx) * 1.03, cy + (y - cy) * 1.04]);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      let v = 48 + (x / width) * 18 - (y / height) * 12 + (rnd() - 0.5) * 14;
      if (inPoly(x, y, bezel)) v = 20 + (rnd() - 0.5) * 10;
      if (inPoly(x, y, o)) {
        v = 215 + (rnd() - 0.5) * 18;
        if (y < inner[0][1] + 14) v = 74;
        if (x < inner[0][0] + 105 && y > inner[0][1] + 14) v = 236;
        if (x > inner[0][0] + 16 && x < inner[0][0] + 90 && y > inner[0][1] + 52 && y < inner[0][1] + 120) v = 54;
        if ((((x * 3 + y * 7) | 0) % 29) === 0 && y > inner[0][1] + 20) v -= 55;
      }
      const i = (y * width + x) * 4;
      data[i] = Math.max(0, Math.min(255, v)); data[i + 1] = Math.max(0, Math.min(255, v)); data[i + 2] = Math.max(0, Math.min(255, v)); data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('BoardDetector finds the full laptop screen with dark header, sidebar and preview card', () => {
  const truth = [[38, 22], [444, 26], [438, 246], [42, 242]];
  const result = new BoardDetector().analyze(synthLaptopUiScene({ screen: truth }));
  assert.ok(result.found, 'laptop screen should be found');
  const expected = orderQuad(truth);
  const actual = orderQuad(result.quad);
  actual.forEach(([x, y], i) => {
    const error = Math.hypot(x - expected[i][0], y - expected[i][1]);
    assert.ok(error < 12, `corner ${i} off by ${error.toFixed(1)}px: ${x.toFixed(1)},${y.toFixed(1)}`);
  });
});
