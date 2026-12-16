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
