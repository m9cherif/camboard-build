import test from 'node:test';
import assert from 'node:assert/strict';
import { MarkerTracker, learnTarget, rgbToHsv, DEFAULT_TARGETS, matchesHsv, skinRgbWeight } from '../js/tracker.js';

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

function synthFinger({ width = 320, height = 180, x = 160, top = 45 } = {}) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let py = 0; py < height; py++) {
    for (let px = 0; px < width; px++) {
      const i = (py * width + px) * 4;
      let r = 90, g = 100, b = 115;
      const arm = py > 115 && px > x - 25 && px < x + 25;
      const hand = Math.hypot(px - x, py - 115) < 28;
      const finger = py >= top && py <= 110 && px >= x - 6 && px <= x + 6;
      if (arm || hand || finger) { r = 212; g = 158; b = 128; }
      data[i] = r; data[i + 1] = g; data[i + 2] = b; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('Finger target tracks the fingertip of a raised finger', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const detection = tracker.detect(synthFinger({ x: 140, top: 42 }));
  assert.ok(detection, 'finger should be detected');
  assert.equal(detection.kind, 'skin');
  assert.ok(Math.abs(detection.raw[0] - 140) < 5, `x=${detection.raw[0]}`);
  assert.ok(Math.abs(detection.raw[1] - 42) < 6, `y=${detection.raw[1]}`);
});

test('Marker tracker falls back to a bare finger when no marker is present', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'red');
  const detection = tracker.detect(synthFinger({ x: 180, top: 50 }));
  assert.ok(detection, 'finger fallback should detect');
  assert.equal(detection.target, 'finger');
  assert.ok(Math.abs(detection.raw[0] - 180) < 6);
  assert.ok(Math.abs(detection.raw[1] - 50) < 7);
});

test('Switching target clears stale tracking gate', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'red');
  tracker.detect(synthFinger({ x: 80, top: 50 }));
  tracker.reset();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const detection = tracker.detect(synthFinger({ x: 240, top: 55 }));
  assert.ok(detection);
  assert.ok(Math.abs(detection.raw[0] - 240) < 6);
});

function synthScene({ width = 320, height = 180, armX = 200, armWidth = 90, top = 35, face = null, skin = [212, 158, 128], background = [90, 100, 115] } = {}) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let py = 0; py < height; py++) {
    for (let px = 0; px < width; px++) {
      const i = (py * width + px) * 4;
      let color = background;
      const arm = py > 105 && px > armX - armWidth / 2 && px < armX + armWidth / 2;
      const hand = Math.hypot(px - armX, py - 105) < 30;
      const finger = py >= top && py <= 100 && px >= armX - 7 && px <= armX + 7;
      const head = face && Math.hypot(px - face.x, py - face.y) < face.r;
      if (arm || hand || finger || head) color = skin;
      data[i] = color[0]; data[i + 1] = color[1]; data[i + 2] = color[2]; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('Finger tracking accepts a large arm and hand cutout', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const detection = tracker.detect(synthScene({ armX: 190, armWidth: 120, top: 30 }));
  assert.ok(detection, 'large arm+hand should be detected');
  assert.ok(Math.abs(detection.raw[0] - 190) < 8, `x=${detection.raw[0]}`);
  assert.ok(Math.abs(detection.raw[1] - 30) < 7, `y=${detection.raw[1]}`);
});

test('Finger tracking prefers a hand over a face-like skin blob', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const detection = tracker.detect(synthScene({ armX: 215, top: 45, face: { x: 80, y: 45, r: 26 } }));
  assert.ok(detection);
  assert.ok(detection.raw[0] > 170, `expected hand x, got ${detection.raw[0]}`);
  assert.ok(detection.raw[1] < 80, `expected fingertip y, got ${detection.raw[1]}`);
});

test('Finger tracking reacquires across the frame without ROI lock', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const first = tracker.detect(synthScene({ armX: 65, top: 50 }));
  assert.ok(first);
  const second = tracker.detect(synthScene({ armX: 250, top: 55 }));
  assert.ok(second, 'should jump to the hand elsewhere in frame');
  assert.ok(Math.abs(second.raw[0] - 250) < 8, `x=${second.raw[0]}`);
  assert.ok(Math.abs(second.raw[1] - 55) < 7, `y=${second.raw[1]}`);
});

test('Finger tracking keeps the tip at the top while the hand moves', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  tracker.detect(synthScene({ armX: 120, top: 50 }));
  tracker.detect(synthScene({ armX: 130, top: 55 }));
  const detection = tracker.detect(synthScene({ armX: 110, top: 45 }));
  assert.ok(detection);
  assert.ok(Math.abs(detection.raw[1] - 45) < 7, `tip y=${detection.raw[1]}`);
  assert.ok(Math.abs(detection.raw[0] - 110) < 8, `tip x=${detection.raw[0]}`);
});

test('Finger tracking handles pale desaturated skin', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const detection = tracker.detect(synthScene({ armX: 150, top: 40, skin: [205, 188, 180] }));
  assert.ok(detection, 'pale skin should be detected');
  assert.ok(Math.abs(detection.raw[0] - 150) < 8);
});


function synthPointingHand({ width = 320, height = 180, tipX = 120, tipY = 88, skin = [170, 120, 100], background = [242, 236, 224] } = {}) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      let color = background;
      const arm = x >= 220 && y >= 72 && y <= 118;
      const palm = x >= 185 && x < 235 && y >= 60 && y <= 122;
      const finger = x >= tipX && y >= tipY - 5 && y <= tipY + 5;
      if (arm || palm || finger) color = skin;
      const i = (y * width + x) * 4;
      data[i] = color[0]; data[i + 1] = color[1]; data[i + 2] = color[2]; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('Skin detection rejects warm-white screen pixels', () => {
  assert.equal(skinRgbWeight(242, 236, 224), 0);
  assert.ok(skinRgbWeight(170, 120, 100) > 0);
});

test('Finger tracking ignores a warm-white screen and finds the pointing fingertip', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const detection = tracker.detect(synthPointingHand({ tipX: 120, tipY: 88 }));
  assert.ok(detection, 'pointing hand should be detected against a bright screen');
  assert.ok(detection.raw[0] < 138 && detection.raw[0] > 110, `tip x=${detection.raw[0]}`);
  assert.ok(Math.abs(detection.raw[1] - 88) < 9, `tip y=${detection.raw[1]}`);
  assert.ok(detection.blob.size < 6000, `blob too large: ${detection.blob.size}`);
});

function synthScreenOnly({ width = 320, height = 180 } = {}) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const onScreen = y > 35 && y < 150 && x > 30 && x < 300;
      const color = onScreen ? [185, 160, 135] : [90, 100, 115];
      const i = (y * width + x) * 4;
      data[i] = color[0]; data[i + 1] = color[1]; data[i + 2] = color[2]; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

function synthDeskOnly({ width = 320, height = 180 } = {}) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const color = y > 150 ? [160, 120, 95] : [90, 100, 115];
      const i = (y * width + x) * 4;
      data[i] = color[0]; data[i + 1] = color[1]; data[i + 2] = color[2]; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('Finger tracking ignores a skin-toned screen with no hand', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  assert.equal(tracker.detect(synthScreenOnly()), null);
});

test('Finger tracking ignores a skin-toned desk edge with no hand', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  assert.equal(tracker.detect(synthDeskOnly()), null);
});

function synthPersonScene({ width = 320, height = 180, armX = 200, armWidth = 240, top = 28, face = { x: 70, y: 55, r: 34 }, skin = [182, 126, 99], background = [90, 100, 115] } = {}) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      let color = background;
      const arm = y > 80 && x > armX - armWidth / 2 && x < armX + armWidth / 2;
      const hand = Math.hypot(x - armX, y - 80) < 42;
      const finger = y >= top && y <= 76 && x >= armX - 9 && x <= armX + 9;
      const head = Math.hypot(x - face.x, y - face.y) < face.r;
      const neck = y > face.y + face.r - 4 && y < 150 && x > face.x - 24 && x < face.x + 24;
      if (arm || hand || finger || head || neck) color = skin;
      const i = (y * width + x) * 4;
      data[i] = color[0]; data[i + 1] = color[1]; data[i + 2] = color[2]; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('Wide arm is no longer rejected while tracking the fingertip', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const detection = tracker.detect(synthPersonScene({ armWidth: 180 }));
  assert.ok(detection);
  assert.ok(Math.abs(detection.raw[0] - 200) < 10, `x=${detection.raw[0]}`);
  assert.ok(Math.abs(detection.raw[1] - 28) < 10, `y=${detection.raw[1]}`);
});

test('AI seed locks tracking to the pointing hand in a merged face-and-arm silhouette', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  tracker.seed(200 / 320, 28 / 180, 8);
  for (let i = 0; i < 22; i++) {
    const x = i > 12 ? 210 : 200;
    const top = i > 18 ? 22 : 28;
    const detection = tracker.detect(synthPersonScene({ armX: x, armWidth: 240, top }));
    assert.ok(detection, `frame ${i} should stay locked`);
    assert.ok(Math.abs(detection.raw[0] - x) < 14, `frame ${i} x=${detection.raw[0]}`);
    assert.ok(detection.raw[1] < 40, `frame ${i} y=${detection.raw[1]}`);
  }
});

test('reset clears an active AI seed', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  tracker.seed(200 / 320, 28 / 180, 8);
  tracker.reset();
  assert.equal(tracker.seedPoint, null);
  assert.equal(tracker.seedFrames, 0);
});

test('AI seed focuses tracking on the seeded hand and ignores a separate face blob', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  tracker.seed(210 / 320, 28 / 180, 12);
  assert.deepEqual(tracker.gate.point, [210 / 320, 28 / 180]);
  for (let i = 0; i < 12; i++) {
    const armX = 210 + (i > 5 ? 8 : 0);
    const detection = tracker.detect(synthPersonScene({ armX, armWidth: 80, top: 28, face: { x: 40, y: 55, r: 25 } }));
    assert.ok(detection, `frame ${i} should detect the seeded hand`);
    assert.ok(Math.abs(detection.raw[0] - armX) < 14, `frame ${i} x=${detection.raw[0]}`);
    assert.ok(detection.raw[1] < 40, `frame ${i} y=${detection.raw[1]}`);
  }
});

test('Seeded tracking follows a moving fingertip without jumping to the face', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  tracker.seed(190 / 320, 28 / 180, 12);
  let maxJump = 0;
  let prev = null;
  for (let i = 0; i < 20; i++) {
    const armX = 190 + i * 3;
    const detection = tracker.detect(synthPersonScene({ armX, armWidth: 80, top: 28, face: { x: 40, y: 55, r: 25 } }));
    assert.ok(detection, `frame ${i} should stay locked`);
    assert.ok(detection.raw[0] > 175, `frame ${i} jumped to face x=${detection.raw[0]}`);
    if (prev) maxJump = Math.max(maxJump, Math.hypot(detection.raw[0] - prev[0], detection.raw[1] - prev[1]));
    prev = detection.raw;
  }
  assert.ok(maxJump < 25, `unexpected jump ${maxJump}`);
});

function synthSilhouette(draw, width = 320, height = 180) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const color = draw(x, y) ? [182, 126, 99] : [90, 100, 115];
      const i = (y * width + x) * 4;
      data[i] = color[0]; data[i + 1] = color[1]; data[i + 2] = color[2]; data[i + 3] = 255;
    }
  }
  return { data, width, height };
}

test('Finger tracking rejects a face-only silhouette', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const face = synthSilhouette((x, y) => Math.hypot(x - 160, y - 80) < 42);
  assert.equal(tracker.detect(face), null);
});

test('Finger tracking rejects a hand silhouette with no extended fingertip', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const hand = synthSilhouette((x, y) => Math.hypot(x - 160, y - 100) < 38 || (y > 100 && Math.abs(x - 160) < 25));
  assert.equal(tracker.detect(hand), null);
});

test('Finger tracking returns the fingertip, not the palm center', () => {
  const tracker = new MarkerTracker();
  tracker.target = DEFAULT_TARGETS.find((t) => t.name === 'finger');
  const pointing = synthSilhouette((x, y) => {
    const arm = y > 110 && Math.abs(x - 160) < 22;
    const palm = Math.hypot(x - 160, y - 105) < 36;
    const finger = y >= 30 && y <= 100 && Math.abs(x - 160) < 7;
    return arm || palm || finger;
  });
  const detection = tracker.detect(pointing);
  assert.ok(detection);
  assert.ok(Math.abs(detection.raw[0] - 160) < 5, `x=${detection.raw[0]}`);
  assert.ok(detection.raw[1] < 38, `tip y=${detection.raw[1]}`);
});
