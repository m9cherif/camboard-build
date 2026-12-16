import test from 'node:test';
import assert from 'node:assert/strict';
import {
  OneEuroFilter, refineCentroid, AdaptiveGate, QuadConsensus,
  fitHomographyN, median, snapPoint, predictPoint, confidenceGate,
} from '../js/precision.js';
import { applyHomography, dist } from '../js/geometry.js';

test('one euro filter converges on a static value', () => {
  const filter = new OneEuroFilter();
  filter.filter(0.5, 0);
  for (let i = 1; i <= 60; i++) filter.filter(0.5 + (i % 2 ? 0.02 : -0.02), i / 30);
  assert.ok(Math.abs(filter.x - 0.5) < 0.01);
});

test('one euro filter tracks a moving target without lag blowup', () => {
  const filter = new OneEuroFilter();
  let t = 0;
  for (let i = 0; i <= 90; i++) {
    t = i / 30;
    filter.filter(0.1 + t * 0.2, t);
  }
  assert.ok(Math.abs(filter.x - (0.1 + t * 0.2)) < 0.05);
});

test('refineCentroid finds a sub-pixel centre', () => {
  const sample = (x, y) => {
    const dx = x - 10.35;
    const dy = y - 7.7;
    return Math.exp(-(dx * dx + dy * dy) / 4);
  };
  const [x, y] = refineCentroid(sample, 10, 8, 4);
  assert.ok(Math.abs(x - 10.35) < 0.25);
  assert.ok(Math.abs(y - 7.7) < 0.25);
});

test('refineCentroid returns null on an empty window', () => {
  assert.equal(refineCentroid(() => 0, 5, 5, 3), null);
});

test('adaptive gate shrinks to a window and widens when missing', () => {
  const gate = new AdaptiveGate({ base: 0.1, grow: 0.05, max: 0.4, maxMiss: 3 });
  assert.equal(gate.roi(100, 100), null);
  gate.hit(0.5, 0.5, 1 / 30);
  const tight = gate.roi(200, 100);
  assert.ok(tight.x1 - tight.x0 < 200);
  gate.miss();
  gate.miss();
  const wide = gate.roi(200, 100);
  assert.ok(wide.x1 - wide.x0 > tight.x1 - tight.x0);
  for (let i = 0; i < 5; i++) gate.miss();
  assert.equal(gate.roi(200, 100), null);
});

test('quad consensus medians jittery corners', () => {
  const consensus = new QuadConsensus(3);
  consensus.push([[0, 0], [1, 0], [1, 1], [0, 1]]);
  consensus.push([[0.01, 0], [1, 0], [1, 1], [0, 1]]);
  const result = consensus.push([[0.02, 0], [1, 0], [1, 1], [0, 1]]);
  assert.equal(result.count, 3);
  assert.ok(Math.abs(result.corners[0][0] - 0.01) < 1e-9);
  assert.ok(result.spread > 0);
});

test('median handles even and odd lengths', () => {
  assert.equal(median([3, 1, 2]), 2);
  assert.equal(median([4, 1, 3, 2]), 2.5);
});

test('fitHomographyN recovers a planar mapping from 9 points', () => {
  const h = [1.2, 0.1, 0.05, -0.08, 1.1, 0.02, 0.001, -0.002, 1];
  const src = [];
  const dst = [];
  for (let y = 0; y < 3; y++) {
    for (let x = 0; x < 3; x++) {
      const sx = x / 2;
      const sy = y / 2;
      src.push([sx, sy]);
      const [u, v] = applyHomography(h, sx, sy);
      dst.push([u, v]);
    }
  }
  const fitted = fitHomographyN(src, dst);
  assert.ok(fitted);
  for (const [sx, sy] of src) {
    const [u, v] = applyHomography(fitted, sx, sy);
    const [eu, ev] = applyHomography(h, sx, sy);
    assert.ok(dist(u, v, eu, ev) < 1e-6);
  }
});

test('fitHomographyN rejects too few points', () => {
  assert.equal(fitHomographyN([[0, 0]], [[0, 0]]), null);
});

test('snapPoint rounds to the grid', () => {
  const snapped = snapPoint({ x: 0.42, y: 0.61 }, 0.1);
  assert.equal(snapped.x.toFixed(1), '0.4');
  assert.equal(snapped.y.toFixed(1), '0.6');
});

test('predictPoint compensates latency', () => {
  const p = predictPoint({ x: 0.2, y: 0.3 }, [1, 2], 50);
  assert.ok(Math.abs(p.x - 0.25) < 1e-9);
  assert.ok(Math.abs(p.y - 0.4) < 1e-9);
});

test('confidenceGate filters weak detections', () => {
  assert.equal(confidenceGate(0.5), true);
  assert.equal(confidenceGate(0.1), false);
});
