function point(landmarks, index) {
  const p = landmarks.landmark ? landmarks.landmark[index] : landmarks[index];
  return [Number(p.x), Number(p.y)];
}

function distance(a, b) {
  return Math.hypot(a[0] - b[0], a[1] - b[1]);
}

function pixelDistance(a, b, width, height) {
  return Math.hypot((a[0] - b[0]) * width, (a[1] - b[1]) * height);
}

export function fingersUp(landmarks) {
  const wrist = point(landmarks, 0);
  const tips = { index: 8, middle: 12, ring: 16, pinky: 20 };
  const pips = { index: 6, middle: 10, ring: 14, pinky: 18 };
  const result = {};
  for (const finger of Object.keys(tips)) {
    result[finger] = distance(point(landmarks, tips[finger]), wrist)
      > distance(point(landmarks, pips[finger]), wrist);
  }
  const thumbTip = point(landmarks, 4);
  const thumbIp = point(landmarks, 3);
  result.thumb = distance(thumbTip, wrist) > distance(thumbIp, wrist);
  return {
    thumb: result.thumb,
    index: result.index,
    middle: result.middle,
    ring: result.ring,
    pinky: result.pinky,
  };
}

export function detectGesture(
  landmarks,
  { leftThreshold = 25, rightThreshold = 35, width = 640, height = 480 } = {},
) {
  const fingers = fingersUp(landmarks);
  const indexMiddleDistance = pixelDistance(point(landmarks, 8), point(landmarks, 12), width, height);
  const thumbIndexDistance = pixelDistance(point(landmarks, 4), point(landmarks, 8), width, height);
  const openPalm = Object.values(fingers).every(Boolean);
  const closedFist = Object.values(fingers).every((up) => !up);
  const leftPinch = fingers.index && fingers.middle && indexMiddleDistance < leftThreshold;
  const rightPinch = fingers.index && fingers.thumb && thumbIndexDistance < rightThreshold;
  return {
    fingers,
    indexMiddleDistance,
    thumbIndexDistance,
    leftPinch,
    rightPinch,
    openPalm,
    closedFist,
  };
}
