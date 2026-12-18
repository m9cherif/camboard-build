import test from 'node:test';
import assert from 'node:assert/strict';
import { Calibration } from '../js/calibration.js';

globalThis.localStorage = {
  store: new Map(),
  getItem(k) { return this.store.has(k) ? this.store.get(k) : null; },
  setItem(k, v) { this.store.set(k, String(v)); },
  removeItem(k) { this.store.delete(k); },
};

test('calibration maps camera corners onto the unit board', () => {
  const cal = new Calibration();
  const corners = [[0.1, 0.11], [0.9, 0.1], [0.88, 0.88], [0.12, 0.9]];
  cal.setFromCameraQuad(corners, 'test', 0.9);
  const expected = [[0, 0], [1, 0], [1, 1], [0, 1]];
  corners.forEach(([x, y], i) => {
    const p = cal.project({ x, y });
    assert.ok(Math.abs(p.x - expected[i][0]) < 1e-6, `corner ${i} x=${p.x}`);
    assert.ok(Math.abs(p.y - expected[i][1]) < 1e-6, `corner ${i} y=${p.y}`);
  });
  const check = cal.validate();
  assert.ok(check.ok);
});

test('calibration persists and round-trips', () => {
  const cal = new Calibration();
  cal.setFromCameraQuad([[0.05, 0.06], [0.95, 0.05], [0.94, 0.92], [0.04, 0.9]], 'persist');
  const restored = Calibration.load();
  assert.ok(restored.homography);
  const projected = restored.project({ x: 0.95, y: 0.05 });
  assert.ok(Math.abs(projected.x - 1) < 1e-6);
  assert.ok(Math.abs(projected.y - 0) < 1e-6);
});

test('isInsideBoard rejects points outside the projected quad', () => {
  const cal = new Calibration();
  cal.setFromCameraQuad([[0.25, 0.25], [0.75, 0.25], [0.75, 0.75], [0.25, 0.75]], 'inside');
  assert.ok(cal.isInsideBoard({ x: 0.5, y: 0.5 }));
  assert.ok(!cal.isInsideBoard({ x: 0.05, y: 0.5 }));
});

test('export and import preserve the homography', () => {
  const cal = new Calibration();
  cal.setFromCameraQuad([[0.05, 0.06], [0.95, 0.05], [0.94, 0.92], [0.04, 0.9]], 'exp');
  const text = cal.export();
  const other = new Calibration();
  const result = other.import(text);
  assert.ok(result.ok);
  assert.ok(other.homography);
});

test('underlay sampling at board point returns the camera point under the fingertip', () => {
  const cal = new Calibration();
  const corners = [[38, 22], [444, 26], [438, 246], [42, 242]].map(([x, y]) => [x / 480, y / 270]);
  cal.setFromCameraQuad(corners, 'warp', 0.9);
  const fingertipOnScreen = { x: 0.55, y: 0.42 };
  const board = cal.project(fingertipOnScreen);
  const sampledCamera = cal.unproject(board);
  assert.ok(Math.abs(sampledCamera.x - fingertipOnScreen.x) < 1e-6);
  assert.ok(Math.abs(sampledCamera.y - fingertipOnScreen.y) < 1e-6);
  assert.ok(cal.isInsideBoard(fingertipOnScreen), 'fingertip lies on the physical screen');
});
