import test from 'node:test';
import assert from 'node:assert/strict';
import { MarkerTracker, learnTarget, rgbToHsv, DEFAULT_TARGETS, matchesHsv } from '../js/tracker.js';

function synthDot({ width = 200, height = 150, cx = 120, cy = 80, radius = 9, color = [230, 30, 40] }) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 4;
      const inDot = Math.hypot(x - cx, y - cy) <= radius;
      const v = inDot ? color : [110, 120, 130];
      data[i] = v[0]; data[i + 1] = v[1]; data[i + 2] = v[2]; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('rgbToHsv classifies primary colors', () => {
  assert.ok(Math.abs(rgbToHsv(255, 0, 0)[0] - 0) < 1);
  assert.ok(Math.abs(rgbToHsv(0, 255, 0)[0] - 120) < 1);
  assert.ok(Math.abs(rgbToHsv(0, 0, 255)[0] - 240) < 1);
});

test('red preset matches a red pixel and rejects blue', () => {
  const red = DEFAULT_TARGETS.find((t) => t.name === 'red');
  assert.ok(matchesHsv(rgbToHsv(230, 40, 45), red) > 0);
  assert.equal(matchesHsv(rgbToHsv(40, 60, 230), red), 0);
});

test('learnTarget recovers a custom hue', () => {
  const image = synthDot({ color: [40, 200, 190] });
  const target = learnTarget(image, 120, 80, 6);
  assert.ok(target);
  assert.ok(target.h > 150 && target.h < 200, `hue was ${target.h}`);
});

test('MarkerTracker locates the marker centroid', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'red');
  const image = synthDot({ cx: 130, cy: 70, radius: 10 });
  const detection = tracker.detect(image);
  assert.ok(detection, 'marker should be detected');
  assert.ok(Math.abs(detection.raw[0] - 130) < 4, `x=${detection.raw[0]}`);
  assert.ok(Math.abs(detection.raw[1] - 70) < 4, `y=${detection.raw[1]}`);
  assert.ok(detection.confidence > 0);
});

test('MarkerTracker stays stable across noisy frames', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'red');
  let last = null;
  for (let i = 0; i < 30; i++) {
    const jitter = (i % 2) * 4 - 2;
    const detection = tracker.detect(synthDot({ cx: 100 + jitter, cy: 60, radius: 9 }));
    if (detection) last = detection;
  }
  assert.ok(last);
  assert.ok(Math.abs(last.x - 100) < 5);
});

test('MarkerTracker reports null when marker missing', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'red');
  const detection = tracker.detect(synthDot({ color: [110, 120, 130] }));
  assert.equal(detection, null);
});
