import test from 'node:test';
import assert from 'node:assert/strict';
import { GestureEngine } from '../js/gestures.js';

function makeEngine() {
  const engine = new GestureEngine({ dwellMs: 900, rightClickMs: 1800, cooldownMs: 650 });
  engine.enabled = true;
  return engine;
}

test('dwell click fires only after holding still for the dwell time', () => {
  const engine = makeEngine();
  let clicks = 0;
  engine.addEventListener('click', () => { clicks++; });
  const point = { x: 0.5, y: 0.5 };
  engine.update(point, 0);
  engine.update(point, 500);
  assert.equal(clicks, 0);
  engine.update(point, 900);
  assert.equal(clicks, 1);
});

test('leaving the board cancels an in-progress dwell before it can click', () => {
  const engine = makeEngine();
  let clicks = 0;
  engine.addEventListener('click', () => { clicks++; });
  const point = { x: 0.5, y: 0.5 };
  engine.update(point, 0);
  engine.update(point, 500);
  engine.update(null, 600);
  engine.update(point, 1000);
  engine.update(point, 1500);
  assert.equal(clicks, 0);
  engine.update(point, 1900);
  assert.equal(clicks, 1);
});
