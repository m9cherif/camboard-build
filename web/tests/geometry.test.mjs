import test from 'node:test';
import assert from 'node:assert/strict';
import {
  homographyFromQuads, applyHomography, invertHomography, orderQuad,
  quadQuality, polygonArea, pointInPolygon, lineIntersection, KalmanFilter, clamp,
} from '../js/geometry.js';

test('homography maps source quad to destination quad', () => {
  const src = [[12, 20], [300, 10], [280, 190], [20, 210]];
  const dst = [[0, 0], [1, 0], [1, 1], [0, 1]];
  const h = homographyFromQuads(src, dst);
  src.forEach(([x, y], i) => {
    const [u, v] = applyHomography(h, x, y);
    assert.ok(Math.abs(u - dst[i][0]) < 1e-6);
    assert.ok(Math.abs(v - dst[i][1]) < 1e-6);
  });
});

test('inverse homography round-trips', () => {
  const src = [[0, 0], [640, 0], [640, 480], [0, 480]];
  const dst = [[0.1, 0.1], [0.9, 0.05], [0.95, 0.9], [0.05, 0.8]];
  const h = homographyFromQuads(src, dst);
  const inv = invertHomography(h);
  const [u, v] = applyHomography(h, 320, 240);
  const [x, y] = applyHomography(inv, u, v);
  assert.ok(Math.abs(x - 320) < 1e-6);
  assert.ok(Math.abs(y - 240) < 1e-6);
});

test('orderQuad returns tl,tr,br,bl', () => {
  const shuffled = [[280, 190], [12, 20], [20, 210], [300, 10]];
  const q = orderQuad(shuffled);
  assert.deepEqual(q, [[12, 20], [300, 10], [280, 190], [20, 210]]);
});

test('quadQuality prefers rectangles', () => {
  const rect = quadQuality([[0, 0], [160, 0], [160, 100], [0, 100]]);
  const skew = quadQuality([[0, 0], [160, 60], [120, 100], [0, 100]]);
  assert.ok(rect.score > skew.score);
  assert.ok(rect.rectangularity > 0.95);
});

test('polygonArea and pointInPolygon agree', () => {
  const quad = [[0, 0], [10, 0], [10, 10], [0, 10]];
  assert.equal(polygonArea(quad), 100);
  assert.ok(pointInPolygon(quad, 5, 5));
  assert.ok(!pointInPolygon(quad, 15, 5));
});

test('lineIntersection finds cross point', () => {
  const p = lineIntersection([0, 0], [10, 10], [0, 10], [10, 0]);
  assert.ok(Math.abs(p[0] - 5) < 1e-9);
  assert.ok(Math.abs(p[1] - 5) < 1e-9);
});

test('Kalman filter converges to a noisy target', () => {
  const kf = new KalmanFilter({ processNoise: 0.02, measurementNoise: 0.4 });
  let estimate = null;
  for (let i = 0; i < 80; i++) {
    const noise = Math.sin(i * 12.9898) * 0.02;
    estimate = kf.update([0.5 + noise, 0.25 - noise], 1 / 30);
  }
  assert.ok(Math.abs(estimate[0] - 0.5) < 0.02);
  assert.ok(Math.abs(estimate[1] - 0.25) < 0.02);
});

test('clamp bounds values', () => {
  assert.equal(clamp(5, 0, 1), 1);
  assert.equal(clamp(-3, 0, 1), 0);
});
