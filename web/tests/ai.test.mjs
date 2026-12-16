import test from 'node:test';
import assert from 'node:assert/strict';
import { parseQuadJSON } from '../js/ai.js';

test('parseQuadJSON reads normalized corners', () => {
  const result = parseQuadJSON('{"corners":[[0.1,0.1],[0.9,0.12],[0.88,0.9],[0.12,0.88]],"confidence":0.8}', 1000, 800);
  assert.ok(result);
  assert.equal(result.quad.length, 4);
  assert.ok(Math.abs(result.quad[0][0] - 0.1) < 1e-9);
  assert.equal(result.confidence, 0.8);
});

test('parseQuadJSON converts pixel coordinates', () => {
  const result = parseQuadJSON('[[100,80],[900,90],[880,700],[120,690]]', 1000, 800);
  assert.ok(result);
  assert.ok(Math.abs(result.quad[0][1] - 0.1) < 0.02);
});

test('parseQuadJSON tolerates code fences and prose', () => {
  const text = 'Here you go:\n```json\n{"points":[[0.2,0.2],[0.8,0.2],[0.8,0.8],[0.2,0.8]]}\n```';
  const result = parseQuadJSON(text, 100, 100);
  assert.ok(result);
  assert.equal(result.quad.length, 4);
});

test('parseQuadJSON rejects empty or degenerate answers', () => {
  assert.equal(parseQuadJSON('{"corners":[],"confidence":0}', 100, 100), null);
  assert.equal(parseQuadJSON('{"corners":[[0.5,0.5],[0.5,0.5],[0.5,0.5],[0.5,0.5]]}', 100, 100), null);
  assert.equal(parseQuadJSON('no json here', 100, 100), null);
});
