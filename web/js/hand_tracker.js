const MODEL_URL = new URL('../models/hand_landmarker.task', import.meta.url).href;
const WASM_URL = new URL('../vendor/mediapipe/wasm', import.meta.url).href.replace(/\/$/, '');
const VISION_URL = new URL('../vendor/mediapipe/vision_bundle.mjs', import.meta.url).href;

export class HandTracker {
  constructor({ modelPath = MODEL_URL, wasmPath = WASM_URL, visionPath = VISION_URL } = {}) {
    this.modelPath = modelPath;
    this.wasmPath = wasmPath;
    this.visionPath = visionPath;
    this.landmarker = null;
    this.lastTimestamp = 0;
    this.delegate = 'GPU';
  }

  async init() {
    if (this.landmarker) return this;
    const modelPromise = fetch(this.modelPath, { cache: 'force-cache' })
      .then((response) => {
        if (!response.ok) throw new Error(`Hand model HTTP ${response.status}`);
        return response.arrayBuffer();
      })
      .then((buffer) => new Uint8Array(buffer));
    const vision = await import(this.visionPath);
    const fileset = await vision.FilesetResolver.forVisionTasks(this.wasmPath);
    const modelBuffer = await modelPromise;
    const options = (delegate) => ({
      baseOptions: { modelAssetBuffer: modelBuffer, delegate },
      runningMode: 'VIDEO',
      numHands: 1,
      minHandDetectionConfidence: 0.7,
      minHandPresenceConfidence: 0.7,
      minTrackingConfidence: 0.7,
    });
    try {
      this.landmarker = await vision.HandLandmarker.createFromOptions(fileset, options('GPU'));
      this.delegate = 'GPU';
    } catch {
      this.landmarker = await vision.HandLandmarker.createFromOptions(fileset, options('CPU'));
      this.delegate = 'CPU';
    }
    return this;
  }

  detect(video, timestampMs, mirror = true) {
    if (!this.landmarker || !video) return null;
    const width = video.videoWidth || video.width;
    const height = video.videoHeight || video.height;
    if (!width || !height) return null;
    if (typeof video.readyState === 'number' && video.readyState < 2) return null;
    let timestamp = Math.floor(timestampMs);
    if (timestamp <= this.lastTimestamp) timestamp = this.lastTimestamp + 1;
    this.lastTimestamp = timestamp;
    const result = this.landmarker.detectForVideo(video, timestamp);
    const landmarks = result?.landmarks?.[0];
    if (!landmarks || landmarks.length < 21) return null;
    const points = landmarks.map((landmark) => {
      const nx = mirror ? 1 - landmark.x : landmark.x;
      const ny = landmark.y;
      return { nx, ny, x: nx * width, y: ny * height };
    });
    const handedness = result.handedness?.[0]?.[0] || result.handednesses?.[0]?.[0];
    return {
      landmarks,
      points,
      width,
      height,
      mirrored: mirror,
      handedness: handedness?.categoryName || 'Unknown',
      confidence: Number.isFinite(handedness?.score) ? handedness.score : 0.95,
    };
  }

  close() {
    try {
      this.landmarker?.close?.();
    } catch { /* ignore */ }
    this.landmarker = null;
  }
}
