import test from 'node:test';
import assert from 'node:assert/strict';
import { detectGesture, fingersUp } from '../js/gesture_detector.js';

function makeHand({ indexY = 0.2, middleY = 0.25, ringY = 0.8, pinkyY = 0.8, thumb = { x: 0.15, y: 0.45 }, middle = { x: 0.5, y: 0.25 } } = {}) {
  const landmarks = Array.from({ length: 21 }, () => ({ x: 0.5, y: 0.5 }));
  const set = (index, x, y) => { landmarks[index] = { x, y }; };
  set(0, 0.5, 0.9);
  set(1, 0.35, 0.8); set(2, 0.28, 0.65); set(3, 0.22, 0.55); set(4, thumb.x, thumb.y);
  set(5, 0.42, 0.55); set(6, 0.42, 0.4); set(7, 0.42, 0.3); set(8, 0.42, indexY);
  set(9, 0.5, 0.55); set(10, 0.5, 0.4); set(11, middle.x, 0.3); set(12, middle.x, middle.y);
  set(13, 0.58, 0.55); set(14, 0.58, 0.65); set(15, 0.58, 0.72); set(16, 0.58, ringY);
  set(17, 0.66, 0.55); set(18, 0.66, 0.65); set(19, 0.66, 0.72); set(20, 0.66, pinkyY);
  return landmarks;
}

test('fingersUp detects extended index and folded ring/pinky', () => {
  const hand = makeHand({ thumb: { x: 0.3, y: 0.6 }, middle: { x: 0.5, y: 0.8 } });
  const fingers = fingersUp(hand);
  assert.equal(fingers.index, true);
  assert.equal(fingers.middle, false);
  assert.equal(fingers.ring, false);
  assert.equal(fingers.pinky, false);
});

test('detectGesture reports index+middle pinch and open palm', () => {
  const pinchHand = makeHand({ middle: { x: 0.425, y: 0.21 } });
  const pinch = detectGesture(pinchHand);
  assert.equal(pinch.leftPinch, true);
  const palm = detectGesture(makeHand({
    indexY: 0.2, middleY: 0.15, ringY: 0.2, pinkyY: 0.25,
    thumb: { x: 0.25, y: 0.25 }, middle: { x: 0.5, y: 0.18 },
  }));
  assert.equal(palm.openPalm, true);
});
