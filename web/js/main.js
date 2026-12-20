import {
  $, $$, setText, toast, debounce, formatDuration,
  openModal, wireModals, fitCanvas,
} from './ui.js?v=0.4.21';
import { DEFAULTS, OFFLINE, loadSettings, saveSettings, loadJSON, saveJSON, STORAGE, RESOLUTIONS, VERSION } from './config.js?v=0.4.21';
import { Calibration } from './calibration.js?v=0.4.21';
import { BoardDetector } from './detector.js?v=0.4.21';
import { MarkerTracker, DEFAULT_TARGETS, learnTarget, skinRgbWeight } from './tracker.js?v=0.4.21';
import { AIProviderManager } from './ai.js?v=0.4.21';
import { DeviceController, BrowserDevice } from './control.js?v=0.4.21';
import { GestureEngine } from './gestures.js?v=0.4.21';
import { Recorder, canvasToStream, snapshotFromCanvas, downloadBlob, downloadText } from './recorder.js?v=0.4.21';
import { clamp, dist, polygonArea } from './geometry.js?v=0.4.21';
import { QuadConsensus, snapPoint, predictPoint, confidenceGate, OneEuroFilter } from './precision.js?v=0.4.21';
import { HandTracker } from './hand_tracker.js?v=0.4.21';
import { detectGesture } from './gesture_detector.js?v=0.4.21';

const state = {
  settings: loadSettings(),
  detector: new BoardDetector(),
  tracker: new MarkerTracker({ minBlob: loadSettings().minBlob, sensitivity: loadSettings().threshold }),
  ai: null,
  calibration: Calibration.load(),
  control: new DeviceController(),
  browserDevice: new BrowserDevice(),
  gestures: new GestureEngine(),
  recorder: new Recorder(),
  stream: null,
  running: false,
  paused: false,
  calibrating: false,
  dragCorner: -1,
  detectedQuad: null,
  aiCandidates: [],
  customTarget: loadJSON(STORAGE.target, null),
  strokes: loadJSON(STORAGE.ink, []),
  pages: [],
  pageIndex: 0,
  redo: [],
  activeStroke: null,
  consensus: new QuadConsensus(5),
  laser: [],
  lastBoardPoint: null,
  lastRawPoint: null,
  lastAcceptedRaw: null,
  lastAcceptedAt: 0,
  stableFrames: 0,
  boardSize: { width: 1, height: 1 },
  lostFrames: 0,
  fps: 0,
  fpsSamples: [],
  lastFrameAt: performance.now(),
  lastProcessAt: 0,
  processing: false,
  pointerLocked: false,
  aiFinger: null,
  aiFingerBusy: false,
  aiFingerTimer: null,
  aiCanvas: null,
  lastLocalSkin: null,
  backgroundWorker: null,
  backgroundWorkerUrl: null,
  backgroundTimer: null,
  backgroundAudio: null,
  lastPointerSentAt: 0,
  handTracker: null,
  handLoading: false,
  handError: null,
  handFilterX: new OneEuroFilter({ minCutoff: 1.4, beta: 0.08, dCutoff: 1.0 }),
  handFilterY: new OneEuroFilter({ minCutoff: 1.4, beta: 0.08, dCutoff: 1.0 }),
  handCanvas: null,
  warpRenderer: null,
  lastHandGesture: null,
  virtualPinchStarted: null,
  virtualDragging: false,
  virtualLastClick: -10,
  virtualLastRight: -10,
  virtualLastScroll: -10,
  virtualWasRightPinch: false,
};

state.ai = new AIProviderManager(state.settings);
state.gestures.configure({
  dwellMs: state.settings.dwellMs,
  rightClickMs: state.settings.rightClickMs,
  scrollZone: state.settings.scrollZone,
  scrollSpeed: state.settings.scrollSpeed,
});

const ctx = {
  proc: null,
  overlayCamera: null,
  underlay: null,
  ink: null,
  overlay: null,
  snap: null,
  magnifier: null,
  boardSize: { width: 1, height: 1 },
};

let lastRuntimeErrorAt = 0;

function reportRuntimeError(error, label = 'Runtime error') {
  const message = error?.message || String(error);
  setText('trackState', `error: ${message.slice(0, 36)}`);
  setText('statusText', `Error: ${message.slice(0, 44)}`);
  if (typeof console !== 'undefined') console.error(label, error);
  const now = typeof performance !== 'undefined' ? performance.now() : Date.now();
  if (now - lastRuntimeErrorAt > 1500) {
    lastRuntimeErrorAt = now;
    toast(`${label}: ${message}`, 'error', 6000);
  }
}

function settings() {
  return state.settings;
}

function persistSettings() {
  saveSettings(state.settings);
}

function applyTargetPreset(name) {
  if (name === 'custom' && state.customTarget) {
    state.tracker.target = state.customTarget;
  } else {
    const preset = DEFAULT_TARGETS.find((t) => t.name === name)
      || DEFAULT_TARGETS.find((t) => t.name === 'finger')
      || DEFAULT_TARGETS[0];
    state.tracker.target = preset;
  }
  state.tracker.reset();
  state.lastRawPoint = null;
  state.lastAcceptedRaw = null;
  state.lastAcceptedAt = 0;
  state.stableFrames = 0;
  state.lastLocalSkin = null;
  state.lostFrames = 0;
  resetHandTracking();
  resetVirtualGestures(true);
  if (state.running && state.tracker.target?.kind === 'skin') ensureHandTracker();
}

function populateTargets() {
  const select = $('targetSelect');
  select.innerHTML = '';
  for (const target of DEFAULT_TARGETS) {
    const option = document.createElement('option');
    option.value = target.name;
    option.textContent = target.label || (target.name[0].toUpperCase() + target.name.slice(1));
    select.appendChild(option);
  }
  if (state.customTarget) {
    const option = document.createElement('option');
    option.value = 'custom';
    option.textContent = 'Custom (learned)';
    select.appendChild(option);
  }
  const valid = DEFAULT_TARGETS.some((t) => t.name === state.settings.target)
    || (state.settings.target === 'custom' && state.customTarget);
  const selected = valid ? state.settings.target : 'finger';
  state.settings.target = selected;
  select.value = selected;
  applyTargetPreset(selected);
}

async function enumerateDevices() {
  const select = $('camSelect');
  try {
    const devices = await navigator.mediaDevices.enumerateDevices();
    const cams = devices.filter((d) => d.kind === 'videoinput');
    select.innerHTML = '';
    if (!cams.length) {
      select.appendChild(new Option('Default camera', ''));
    }
    cams.forEach((cam, index) => {
      select.appendChild(new Option(cam.label || `Camera ${index + 1}`, cam.deviceId));
    });
    select.value = state.settings.deviceId || cams[0]?.deviceId || '';
  } catch {
    select.innerHTML = '';
    select.appendChild(new Option('Default camera', ''));
  }
}

function resolutionConstraints() {
  const res = RESOLUTIONS[state.settings.resolution] || RESOLUTIONS['1280x720'];
  return {
    width: { ideal: res.width },
    height: { ideal: res.height },
    frameRate: { ideal: state.settings.fps, max: state.settings.fps },
  };
}

async function startCamera(deviceId) {
  if (state.stream) stopCamera();
  try {
    setText('statusText', 'Requesting camera…');
    state.stream = await navigator.mediaDevices.getUserMedia({
      audio: false,
      video: {
        ...resolutionConstraints(),
        deviceId: (deviceId || state.settings.deviceId) ? { exact: deviceId || state.settings.deviceId } : undefined,
        facingMode: 'environment',
      },
    });
    const video = $('video');
    video.srcObject = state.stream;
    const syncPreview = () => resizeCanvases();
    video.addEventListener('loadedmetadata', syncPreview, { once: true });
    await video.play().catch(() => {});
    if (video.videoWidth) syncPreview();
    state.running = true;
    state.lastProcessAt = 0;
    resetHandTracking();
    if (!state.handTracker) state.handError = null;
    if (state.tracker.target?.kind === 'skin') ensureHandTracker();
    if (document.hidden) startBackgroundLoop();
    $('statusPill').classList.add('live');
    setText('statusText', 'Camera connected');
    setText('cameraState', 'live');
    $('btnStart').textContent = 'Restart';
    await enumerateDevices();
    if (deviceId) {
      state.settings.deviceId = deviceId;
      persistSettings();
    }
    const manualCalibration = state.calibration.homography && state.calibration.source === 'manual';
    if (settings().autoDetect && !manualCalibration) {
      setTimeout(() => detectBoard({ silent: true }), 700);
    }
    syncAiTrackerLoop();
    toast('Camera started', 'success');
  } catch (error) {
    setText('statusText', 'Camera permission needed');
    $('statusPill').classList.remove('live');
    toast(`Camera unavailable: ${error.message}`, 'error', 6000);
  }
}

function ensureBackgroundAudio() {
  try {
    if (state.backgroundAudio) {
      if (state.backgroundAudio.context.state === 'suspended') state.backgroundAudio.context.resume().catch(() => {});
      return;
    }
    const AudioCtor = window.AudioContext || window.webkitAudioContext;
    if (!AudioCtor) return;
    const context = new AudioCtor();
    const gain = context.createGain();
    gain.gain.value = 0.00001;
    const oscillator = context.createOscillator();
    oscillator.frequency.value = 30;
    oscillator.connect(gain).connect(context.destination);
    oscillator.start();
    context.resume().catch(() => {});
    state.backgroundAudio = { context, oscillator, gain };
  } catch { /* audio keepalive is best-effort */ }
}

function stopBackgroundLoop() {
  if (state.backgroundWorker) {
    state.backgroundWorker.terminate();
    state.backgroundWorker = null;
  }
  if (state.backgroundWorkerUrl) {
    URL.revokeObjectURL(state.backgroundWorkerUrl);
    state.backgroundWorkerUrl = null;
  }
  if (state.backgroundTimer) {
    clearInterval(state.backgroundTimer);
    state.backgroundTimer = null;
  }
}

function backgroundTick() {
  if (!state.running || state.paused || !document.hidden) return;
  try {
    processFrame(performance.now());
  } catch (error) {
    reportRuntimeError(error, 'Background frame error');
  }
}

function startBackgroundLoop() {
  if (!state.running || !document.hidden) return;
  if (state.backgroundWorker || state.backgroundTimer) return;
  ensureBackgroundAudio();
  const interval = Math.max(16, Math.round(1000 / Math.max(settings().fps, 10)));
  try {
    const source = `let timer=null;onmessage=(event)=>{if(timer)clearInterval(timer);const ms=Math.max(16,Number(event.data&&event.data.interval)||33);timer=setInterval(()=>postMessage(1),ms);};`;
    const url = URL.createObjectURL(new Blob([source], { type: 'text/javascript' }));
    const worker = new Worker(url);
    state.backgroundWorkerUrl = url;
    worker.onmessage = backgroundTick;
    worker.postMessage({ interval });
    state.backgroundWorker = worker;
    state.backgroundTimer = setInterval(backgroundTick, 1000);
  } catch {
    state.backgroundTimer = setInterval(backgroundTick, interval);
  }
  $('video')?.play().catch(() => {});
}

function stopCamera() {
  stopBackgroundLoop();
  resetVirtualGestures(true);
  resetHandTracking();
  state.stream?.getTracks().forEach((track) => track.stop());
  state.stream = null;
  state.running = false;
  if (state.aiFingerTimer) clearTimeout(state.aiFingerTimer);
  state.aiFingerTimer = null;
  state.aiFinger = null;
  state.lastLocalSkin = null;
  state.lastAcceptedRaw = null;
  state.lastAcceptedAt = 0;
  state.stableFrames = 0;
  state.tracker.seedFrames = 0;
  state.tracker.seedPoint = null;
  $('video').srcObject = null;
  $('statusPill').classList.remove('live');
  setText('statusText', 'Camera idle');
  setText('cameraState', 'idle');
  $('btnStart').textContent = 'Start camera';
}

function drawFrameTo(canvas, mirror) {
  const video = $('video');
  if (!video.videoWidth) return false;
  const c = canvas.getContext('2d');
  c.save();
  if (mirror) {
    c.translate(canvas.width, 0);
    c.scale(-1, 1);
  }
  c.drawImage(video, 0, 0, canvas.width, canvas.height);
  c.restore();
  return true;
}

function getWarpRenderer() {
  if (state.warpRenderer !== null) return state.warpRenderer;
  try {
    const canvas = document.createElement('canvas');
    const gl = canvas.getContext('webgl', { alpha: false, antialias: false, premultipliedAlpha: false })
      || canvas.getContext('experimental-webgl');
    if (!gl) {
      state.warpRenderer = false;
      return null;
    }
    const compile = (type, source) => {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
        throw new Error(gl.getShaderInfoLog(shader) || 'Shader compile failed');
      }
      return shader;
    };
    const vertex = compile(gl.VERTEX_SHADER, `
      attribute vec2 aPos;
      varying vec2 vUv;
      void main() {
        vUv = aPos * 0.5 + 0.5;
        gl_Position = vec4(aPos, 0.0, 1.0);
      }
    `);
    const fragment = compile(gl.FRAGMENT_SHADER, `
      precision mediump float;
      uniform sampler2D uVideo;
      uniform float uInv[9];
      uniform float uMirror;
      varying vec2 vUv;
      void main() {
        vec2 b = vec2(vUv.x, 1.0 - vUv.y);
        float d = uInv[6] * b.x + uInv[7] * b.y + uInv[8];
        vec2 cam = vec2(
          (uInv[0] * b.x + uInv[1] * b.y + uInv[2]) / d,
          (uInv[3] * b.x + uInv[4] * b.y + uInv[5]) / d
        );
        vec2 uv = vec2(mix(cam.x, 1.0 - cam.x, uMirror), cam.y);
        gl_FragColor = vec4(texture2D(uVideo, uv).rgb, 1.0);
      }
    `);
    const program = gl.createProgram();
    gl.attachShader(program, vertex);
    gl.attachShader(program, fragment);
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      throw new Error(gl.getProgramInfoLog(program) || 'Shader link failed');
    }
    const buffer = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
    const texture = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    state.warpRenderer = {
      canvas,
      gl,
      program,
      buffer,
      texture,
      aPos: gl.getAttribLocation(program, 'aPos'),
      uVideo: gl.getUniformLocation(program, 'uVideo'),
      uInv: gl.getUniformLocation(program, 'uInv[0]'),
      uMirror: gl.getUniformLocation(program, 'uMirror'),
    };
    return state.warpRenderer;
  } catch (error) {
    state.warpRenderer = false;
    reportRuntimeError(error, 'Underlay warp');
    return null;
  }
}

function drawWarpedUnderlay(canvas) {
  const video = $('video');
  const inverse = state.calibration.inverse;
  if (!video?.videoWidth || !inverse) return false;
  const r = getWarpRenderer();
  if (!r) return false;
  const scale = Math.min(1, 1280 / Math.max(canvas.width, canvas.height));
  const width = Math.max(1, Math.round(canvas.width * scale));
  const height = Math.max(1, Math.round(canvas.height * scale));
  if (r.canvas.width !== width || r.canvas.height !== height) {
    r.canvas.width = width;
    r.canvas.height = height;
  }
  const gl = r.gl;
  gl.viewport(0, 0, width, height);
  gl.disable(gl.BLEND);
  gl.clearColor(0, 0, 0, 1);
  gl.clear(gl.COLOR_BUFFER_BIT);
  gl.useProgram(r.program);
  gl.bindBuffer(gl.ARRAY_BUFFER, r.buffer);
  gl.enableVertexAttribArray(r.aPos);
  gl.vertexAttribPointer(r.aPos, 2, gl.FLOAT, false, 0, 0);
  gl.activeTexture(gl.TEXTURE0);
  gl.bindTexture(gl.TEXTURE_2D, r.texture);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, video);
  gl.uniform1i(r.uVideo, 0);
  gl.uniform1fv(r.uInv, new Float32Array(inverse));
  gl.uniform1f(r.uMirror, settings().mirror ? 1 : 0);
  gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  ctx.underlay.drawImage(r.canvas, 0, 0, width, height, 0, 0, canvas.width, canvas.height);
  return true;
}

function captureFrame(maxWidth = 960, quality = 0.82) {
  const video = $('video');
  if (!video.videoWidth) return null;
  const scale = Math.min(1, maxWidth / video.videoWidth);
  const canvas = $('snap');
  canvas.width = Math.round(video.videoWidth * scale);
  canvas.height = Math.round(video.videoHeight * scale);
  const c = canvas.getContext('2d', { willReadFrequently: true });
  c.save();
  if (settings().mirror) {
    c.translate(canvas.width, 0);
    c.scale(-1, 1);
  }
  c.drawImage(video, 0, 0, canvas.width, canvas.height);
  c.restore();
  ensureProcSize();
  const proc = $('proc');
  const pctx = getProcContext();
  if (!proc || !pctx) return null;
  pctx.drawImage(canvas, 0, 0, proc.width, proc.height);
  const image = getProcImageData();
  if (!image) return null;
  return {
    canvas,
    dataUrl: canvas.toDataURL('image/jpeg', quality),
    image,
    width: canvas.width,
    height: canvas.height,
  };
}

function captureAISnapshot(maxWidth = 640, quality = 0.62) {
  const video = $('video');
  if (!video.videoWidth) return null;
  if (!state.aiCanvas) state.aiCanvas = document.createElement('canvas');
  const canvas = state.aiCanvas;
  const scale = Math.min(1, maxWidth / video.videoWidth);
  canvas.width = Math.round(video.videoWidth * scale);
  canvas.height = Math.round(video.videoHeight * scale);
  const c = canvas.getContext('2d', { willReadFrequently: true });
  c.save();
  if (settings().mirror) {
    c.translate(canvas.width, 0);
    c.scale(-1, 1);
  }
  c.drawImage(video, 0, 0, canvas.width, canvas.height);
  c.restore();
  return {
    canvas,
    width: canvas.width,
    height: canvas.height,
    dataUrl: canvas.toDataURL('image/jpeg', quality),
    image: c.getImageData(0, 0, canvas.width, canvas.height),
  };
}

function hasSkinNear(image, nx, ny, radiusFrac = 0.04) {
  const cx = nx * image.width;
  const cy = ny * image.height;
  const r = Math.max(5, Math.max(image.width, image.height) * radiusFrac);
  const step = Math.max(1, Math.round(r / 10));
  let hits = 0;
  for (let dy = -r; dy <= r; dy += step) {
    for (let dx = -r; dx <= r; dx += step) {
      if (dx * dx + dy * dy > r * r) continue;
      const x = Math.round(cx + dx);
      const y = Math.round(cy + dy);
      if (x < 0 || y < 0 || x >= image.width || y >= image.height) continue;
      const i = (y * image.width + x) * 4;
      if (skinRgbWeight(image.data[i], image.data[i + 1], image.data[i + 2]) > 0 && ++hits >= 2) return true;
    }
  }
  return false;
}

function syncAiTrackerLoop(delay = 650) {
  if (state.aiFingerTimer) clearTimeout(state.aiFingerTimer);
  state.aiFingerTimer = null;
  if (!state.running || !settings().aiEnabled) return;
  if (!Array.isArray(settings().aiOrder) || !settings().aiOrder.includes('nvidia')) return;
  state.aiFingerTimer = setTimeout(() => { aiFingerTick(); }, delay);
}

async function aiFingerTick() {
  state.aiFingerTimer = null;
  if (!state.running) return;
  if (state.tracker.target?.kind === 'skin') {
    syncAiTrackerLoop(5000);
    return;
  }
  if (state.paused || state.calibrating || !settings().aiEnabled || !settings().aiOrder?.includes('nvidia')) {
    syncAiTrackerLoop(1100);
    return;
  }
  if (state.aiFingerBusy) {
    syncAiTrackerLoop(450);
    return;
  }
  state.aiFingerBusy = true;
  try {
    if (!(await state.ai.nvidiaAvailable())) {
      syncAiTrackerLoop(4000);
      return;
    }
    if (!state.running || state.paused || state.calibrating) return;
    const snap = captureAISnapshot(640, 0.62);
    if (!snap) return;
    const board = state.detectedQuad?.corners || state.calibration?.corners || null;
    const result = await state.ai.locateFinger({
      dataUrl: snap.dataUrl,
      width: snap.width,
      height: snap.height,
      board,
    });
    if (!state.running || state.paused || state.calibrating) return;
    if (!result?.point || result.confidence < 0.4) return;
    const [nx, ny] = result.point;
    if (!hasSkinNear(snap.image, nx, ny, 0.045)) return;
    const localSkinAge = performance.now() - (state.lastLocalSkin?.at || 0);
    if (!state.lastLocalSkin || localSkinAge > 1200) return;
    if (state.lastLocalSkin.confidence >= 0.25) {
      const drift = Math.hypot(nx - state.lastLocalSkin.raw[0], ny - state.lastLocalSkin.raw[1]);
      if (drift > 0.22 || drift <= 0.12) return;
    }
    state.tracker.seed(nx, ny, 12);
    state.aiFinger = { x: nx, y: ny, confidence: result.confidence, at: performance.now() };
  } catch {
    /* local tracker keeps running */
  } finally {
    state.aiFingerBusy = false;
    if (state.running) syncAiTrackerLoop(900);
  }
}

function ensureProcSize() {
  const video = $('video');
  if (!video.videoWidth) return;
  const proc = $('proc');
  const scale = Math.min(1, 320 / video.videoWidth);
  const w = Math.max(64, Math.round(video.videoWidth * scale));
  const h = Math.max(48, Math.round(video.videoHeight * scale));
  if (proc.width !== w || proc.height !== h) {
    proc.width = w;
    proc.height = h;
  }
}

function getProcContext() {
  if (!ctx.proc) {
    const proc = $('proc');
    if (!proc) return null;
    ctx.proc = proc.getContext('2d', { willReadFrequently: true });
  }
  return ctx.proc;
}

function getProcImageData() {
  const proc = $('proc');
  const c = getProcContext();
  if (!proc || !c) return null;
  return c.getImageData(0, 0, proc.width, proc.height);
}

function resizeCanvases() {
  const board = $('board');
  const rect = board.getBoundingClientRect();
  state.boardSize = { width: rect.width, height: rect.height };
  for (const id of ['underlayCanvas', 'inkCanvas', 'overlayCanvas']) {
    fitCanvas($(id), rect.width, rect.height);
  }
  ctx.underlay = $('underlayCanvas').getContext('2d');
  ctx.ink = $('inkCanvas').getContext('2d');
  ctx.overlay = $('overlayCanvas').getContext('2d');
  ctx.magnifier = $('magnifierCanvas').getContext('2d');
  const preview = $('overlayCamera');
  const previewVideo = $('video');
  if (previewVideo?.videoWidth && previewVideo?.videoHeight) {
    preview.parentElement.style.aspectRatio = `${previewVideo.videoWidth} / ${previewVideo.videoHeight}`;
  }
  const wrap = preview.parentElement.getBoundingClientRect();
  fitCanvas(preview, wrap.width, wrap.height);
  ctx.overlayCamera = preview.getContext('2d');
  const proc = $('proc');
  ctx.proc = proc ? proc.getContext('2d', { willReadFrequently: true }) : null;
  redrawInk();
}

function drawStroke(c, stroke, width, height) {
  const pts = stroke.points || [];
  if (!pts.length) return;
  const tool = stroke.tool || 'pen';
  const P = (p) => [p.x * width, p.y * height];
  c.save();
  c.lineCap = tool === 'highlighter' ? 'butt' : 'round';
  c.lineJoin = 'round';
  c.strokeStyle = stroke.color;
  c.fillStyle = stroke.color;
  c.lineWidth = stroke.width;
  c.globalAlpha = stroke.alpha ?? 1;
  if (tool === 'pen' || tool === 'highlighter') {
    if (pts.length === 1) {
      const [x, y] = P(pts[0]);
      c.beginPath();
      c.arc(x, y, c.lineWidth / 2, 0, Math.PI * 2);
      c.fill();
    } else {
      c.beginPath();
      pts.forEach((p, i) => {
        const [x, y] = P(p);
        if (i === 0) c.moveTo(x, y);
        else c.lineTo(x, y);
      });
      c.stroke();
    }
  } else if (tool === 'line' || tool === 'arrow') {
    const [x1, y1] = P(pts[0]);
    const [x2, y2] = P(pts[pts.length - 1]);
    c.beginPath();
    c.moveTo(x1, y1);
    c.lineTo(x2, y2);
    c.stroke();
    if (tool === 'arrow') {
      const angle = Math.atan2(y2 - y1, x2 - x1);
      const len = Math.max(10, stroke.width * 4);
      c.beginPath();
      c.moveTo(x2, y2);
      c.lineTo(x2 - len * Math.cos(angle - 0.42), y2 - len * Math.sin(angle - 0.42));
      c.lineTo(x2 - len * Math.cos(angle + 0.42), y2 - len * Math.sin(angle + 0.42));
      c.closePath();
      c.fill();
    }
  } else if (tool === 'rect' || tool === 'ellipse') {
    const [x1, y1] = P(pts[0]);
    const [x2, y2] = P(pts[pts.length - 1]);
    c.beginPath();
    if (tool === 'rect') c.rect(Math.min(x1, x2), Math.min(y1, y2), Math.abs(x2 - x1), Math.abs(y2 - y1));
    else c.ellipse((x1 + x2) / 2, (y1 + y2) / 2, Math.abs(x2 - x1) / 2, Math.abs(y2 - y1) / 2, 0, 0, Math.PI * 2);
    c.stroke();
  }
  c.restore();
}

function redrawInk() {
  if (!ctx.ink) return;
  const { width, height } = state.boardSize;
  ctx.ink.clearRect(0, 0, width, height);
  for (const stroke of state.strokes) drawStroke(ctx.ink, stroke, width, height);
  if (state.activeStroke) drawStroke(ctx.ink, state.activeStroke, width, height);
}

function moveCrosshair(point) {
  const cross = $('crosshair');
  if (!point) {
    cross.style.display = 'none';
    $('dwellRing').classList.remove('show');
    return;
  }
  cross.style.display = 'block';
  cross.style.left = `${point.x * 100}%`;
  cross.style.top = `${point.y * 100}%`;
  const ring = $('dwellRing');
  const progress = state.gestures.phase === 'hovering' ? state.gestures.progress : 0;
  if (progress > 0 && ['track', 'click'].includes(settings().mode)) {
    ring.classList.add('show');
    ring.style.left = `${point.x * 100}%`;
    ring.style.top = `${point.y * 100}%`;
    const circle = $('dwellProgress');
    const circumference = 2 * Math.PI * 16;
    circle.style.strokeDasharray = `${progress * circumference} ${circumference}`;
  } else {
    ring.classList.remove('show');
  }
}

async function ensureHandTracker() {
  if (state.handTracker || state.handLoading) return state.handTracker;
  state.handLoading = true;
  try {
    const tracker = new HandTracker();
    await tracker.init();
    state.handTracker = tracker;
    state.handError = null;
  } catch (error) {
    state.handError = error?.message || String(error);
    toast(`Hand model failed: ${state.handError}`, 'error', 6000);
  } finally {
    state.handLoading = false;
  }
  return state.handTracker;
}

function resetHandTracking() {
  state.handFilterX.reset();
  state.handFilterY.reset();
  state.lastHandGesture = null;
}

function resetVirtualGestures(release = false) {
  if (release && state.virtualDragging && state.control.connected) {
    state.control.dispatch('pointer.up', { button: 'left' }, true).catch(() => {});
  }
  state.virtualDragging = false;
  state.virtualPinchStarted = null;
  state.virtualWasRightPinch = false;
}

function drawHandFrame() {
  const video = $('video');
  if (!video?.videoWidth) return null;
  if (!state.handCanvas) state.handCanvas = document.createElement('canvas');
  const canvas = state.handCanvas;
  const scale = Math.min(1, 640 / video.videoWidth);
  const width = Math.max(64, Math.round(video.videoWidth * scale));
  const height = Math.max(48, Math.round(video.videoHeight * scale));
  if (canvas.width !== width || canvas.height !== height) {
    canvas.width = width;
    canvas.height = height;
  }
  const c = canvas.getContext('2d', { willReadFrequently: false });
  c.save();
  if (settings().mirror) {
    c.translate(canvas.width, 0);
    c.scale(-1, 1);
  }
  c.drawImage(video, 0, 0, canvas.width, canvas.height);
  c.restore();
  return canvas;
}

function createHandDetection(hand, proc, now) {
  const tip = hand.points[8];
  const rawX = tip.nx * proc.width;
  const rawY = tip.ny * proc.height;
  const seconds = now / 1000;
  const x = state.handFilterX.filter(tip.nx, seconds) * proc.width;
  const y = state.handFilterY.filter(tip.ny, seconds) * proc.height;
  const confidence = clamp(Number(hand.confidence) || 0.95, 0.5, 1);
  const span = Math.hypot(tip.x - hand.points[0].x, tip.y - hand.points[0].y);
  return {
    raw: [rawX, rawY],
    x,
    y,
    smoothed: [x, y],
    velocity: [state.handFilterX.velocity * proc.width, state.handFilterY.velocity * proc.height],
    confidence,
    target: 'finger',
    kind: 'skin',
    source: 'mediapipe',
    hand,
    blob: {
      x, y, size: Math.round(span), bbox: [rawX, rawY, 0, 0],
      fill: 1, aspect: 1, circularity: 1, motion: 0, matchQuality: 1, score: confidence,
    },
    alternatives: [],
    dt: 1 / 30,
  };
}

function handleHandGestures(hand, point, now, insideBoard = true) {
  const connected = state.control.connected;
  const active = hand && connected && settings().livePointer && settings().mode === 'track' && !state.calibrating && insideBoard;
  if (!active) {
    resetVirtualGestures(connected);
    return;
  }
  const scale = hand.width / 640;
  const gesture = detectGesture(hand.landmarks, {
    leftThreshold: 25 * scale,
    rightThreshold: 35 * scale,
    width: hand.width,
    height: hand.height,
  });
  state.lastHandGesture = gesture;
  const seconds = now / 1000;
  if (gesture.leftPinch) {
    if (state.virtualPinchStarted === null) state.virtualPinchStarted = seconds;
    else if (!state.virtualDragging && seconds - state.virtualPinchStarted >= 0.6) {
      state.virtualDragging = true;
      state.control.dispatch('pointer.down', { button: 'left' }, true).catch(() => {});
    }
  } else if (state.virtualPinchStarted !== null) {
    if (state.virtualDragging) {
      state.virtualDragging = false;
      state.control.dispatch('pointer.up', { button: 'left' }, true).catch(() => {});
    } else if (seconds - state.virtualLastClick >= 0.3) {
      state.virtualLastClick = seconds;
      state.control.click('left').catch(() => {});
    }
    state.virtualPinchStarted = null;
  } else {
    state.virtualPinchStarted = null;
  }
  if (gesture.rightPinch && !state.virtualWasRightPinch && seconds - state.virtualLastRight >= 0.3) {
    state.virtualLastRight = seconds;
    state.control.dispatch('pointer.click', { button: 'right' }, true).catch(() => {});
  }
  state.virtualWasRightPinch = gesture.rightPinch;
  if (gesture.openPalm && seconds - state.virtualLastScroll >= 0.3) {
    state.virtualLastScroll = seconds;
    state.control.scroll(100).catch(() => {});
  } else if (gesture.closedFist && seconds - state.virtualLastScroll >= 0.3) {
    state.virtualLastScroll = seconds;
    state.control.scroll(-100).catch(() => {});
  }
}

function processFrame(now) {
  if (!state.running || state.paused) return;
  if (now - state.lastProcessAt < 1000 / Math.max(settings().fps, 10)) return;
  const dt = (now - state.lastProcessAt) / 1000;
  state.lastProcessAt = now;
  ensureProcSize();
  const proc = $('proc');
  if (!drawFrameTo(proc, settings().mirror)) return;
  const handFrame = drawHandFrame();
  const useMediaPipe = state.tracker.target?.kind === 'skin';
  let detection = null;
  let hand = null;
  if (useMediaPipe) {
    if (!state.handTracker) {
      if (!state.handError && !state.handLoading) ensureHandTracker();
      setText('trackState', state.handError ? `hand model error: ${state.handError.slice(0, 30)}` : 'loading hand model…');
      resetVirtualGestures(true);
      moveCrosshair(null);
      updateHud();
      drawOverlayCamera(null);
      return;
    }
    try {
      hand = handFrame ? state.handTracker.detect(handFrame, now, false) : null;
    } catch (error) {
      reportRuntimeError(error, 'MediaPipe hand error');
      hand = null;
    }
    if (hand) detection = createHandDetection(hand, proc, now);
  } else {
    const procCtx = getProcContext();
    if (!procCtx) return;
    const image = procCtx.getImageData(0, 0, proc.width, proc.height);
    const roi = state.tracker.gate.roi(proc.width, proc.height);
    try {
      detection = state.tracker.detect(image, state.tracker.target, roi);
    } catch (error) {
      reportRuntimeError(error, 'Tracker error');
      moveCrosshair(null);
      updateHud();
      return;
    }
  }
  if (detection && detection.kind === 'skin') {
    state.lastLocalSkin = {
      at: performance.now(),
      raw: [detection.raw[0] / proc.width, detection.raw[1] / proc.height],
      confidence: detection.confidence,
    };
  }
  const activeLabel = detection && detection.kind === 'skin' ? ' · finger' : '';
  setText('trackState', detection ? `tracking ${(detection.confidence * 100) | 0}%${activeLabel}` : 'searching');
  $('confidenceFill').style.width = `${((detection ? detection.confidence : 0) * 100).toFixed(0)}%`;

  const minimum = detection?.kind === 'skin' ? 0.16 : 0.12;
  if (!detection || !confidenceGate(detection.confidence, minimum)) {
    resetVirtualGestures(true);
    if (state.activeStroke) finalizeStroke();
    state.stableFrames = 0;
    state.lastAcceptedRaw = null;
    state.lastAcceptedAt = 0;
    state.lostFrames++;
    if (state.lostFrames > 6) onTrackingLost();
    moveCrosshair(null);
    updateHud();
    drawOverlayCamera(detection || null);
    return;
  }
  state.lostFrames = 0;
  const tracked = { x: detection.x / proc.width, y: detection.y / proc.height };
  const continuous = state.lastAcceptedRaw && now - state.lastAcceptedAt < 220;
  const jump = continuous ? dist(state.lastAcceptedRaw.x, state.lastAcceptedRaw.y, tracked.x, tracked.y) : 0;
  const jumpLimit = detection.source === 'mediapipe' ? 0.35 : 0.1;
  state.stableFrames = continuous && jump <= jumpLimit ? Math.min(999, state.stableFrames + 1) : 1;
  state.lastAcceptedRaw = tracked;
  state.lastAcceptedAt = now;
  const canDraw = state.stableFrames >= 3 && detection.confidence >= 0.26;
  const velocity = [(detection.velocity?.[0] || 0) / proc.width, (detection.velocity?.[1] || 0) / proc.height];
  let raw = { x: tracked.x, y: tracked.y };
  raw = predictPoint(raw, velocity, settings().latencyMs || 0);
  raw.x = clamp(raw.x, 0, 1);
  raw.y = clamp(raw.y, 0, 1);
  state.lastRawPoint = raw;

  let boardPoint = { x: raw.x, y: raw.y, calibrated: false };
  if (state.calibration.homography) boardPoint = state.calibration.project(raw);
  if (settings().invertY) boardPoint.y = 1 - boardPoint.y;
  const pointerPoint = { x: clamp(boardPoint.x, 0, 1), y: clamp(boardPoint.y, 0, 1) };
  if (settings().snap) boardPoint = snapPoint(boardPoint, settings().gridSize || 0.05);
  state.lastBoardPoint = boardPoint;
  const insideBoard = isOnBoardSurface(raw) && isInsideBoard(boardPoint);
  const gesturePoint = insideBoard && !state.calibrating && state.gestures.enabled ? pointerPoint : null;
  state.gestures.update(gesturePoint, now);

  if (settings().mode === 'draw' && $('toolSelect')?.value === 'laser') {
    state.laser.push({ x: boardPoint.x, y: boardPoint.y, t: now });
    if (state.laser.length > 40) state.laser.shift();
  }
  moveCrosshair(boardPoint);
  drawOverlayCamera(detection);
  if (settings().livePointer && state.control.connected && !state.calibrating) {
    if (now - state.lastPointerSentAt >= 16) {
      state.lastPointerSentAt = now;
      state.control.move(pointerPoint.x, pointerPoint.y);
    }
  } else {
    state.lastPointerSentAt = 0;
  }
  handleHandGestures(useMediaPipe ? hand : null, pointerPoint, now, insideBoard);
  handleMode(boardPoint, dt, canDraw);
  updateReadouts(boardPoint, detection);
  updateHud();
}

function onTrackingLost() {
  resetVirtualGestures(true);
  if (state.activeStroke) {
    finalizeStroke();
  }
  state.stableFrames = 0;
  state.gestures.reset();
}

function handleMode(point, dt, canDraw = true) {
  const mode = settings().mode;
  if (state.calibrating) return;
  if (!isInsideBoard(point)) return;
  if (mode === 'draw') {
    if (!canDraw) {
      if (state.activeStroke) finalizeStroke();
      return;
    }
    appendStroke(point);
  } else if (mode === 'erase') eraseAt(point);
}

function isInsideBoard(point) {
  const eps = 1e-6;
  return point.x >= -eps && point.x <= 1 + eps && point.y >= -eps && point.y <= 1 + eps;
}

function isOnBoardSurface(raw) {
  if (!state.calibration.corners) return true;
  return state.calibration.isInsideBoard(raw);
}

function appendStroke(point) {
  const tool = $('toolSelect')?.value || 'pen';
  const color = $('color').value;
  const width = Number($('width').value);
  const shape = ['line', 'rect', 'ellipse', 'arrow'].includes(tool);
  if (!state.activeStroke) {
    state.activeStroke = {
      tool,
      color,
      width,
      alpha: tool === 'highlighter' ? 0.32 : 1,
      points: [{ x: point.x, y: point.y }, { x: point.x, y: point.y }],
    };
    if (!shape && tool !== 'highlighter') state.activeStroke.points.pop();
    state.strokes.push(state.activeStroke);
    state.redo = [];
    if (state.strokes.length > 4000) state.strokes.shift();
  } else if (shape) {
    state.activeStroke.points[1] = { x: point.x, y: point.y };
  } else {
    const last = state.activeStroke.points[state.activeStroke.points.length - 1];
    const gap = dist(last.x, last.y, point.x, point.y);
    if (gap < 0.004) return;
    if (gap > 0.1) {
      finalizeStroke();
      appendStroke(point);
      return;
    }
    state.activeStroke.points.push({ x: point.x, y: point.y });
  }
  if (shape) {
    redrawInk();
  } else {
    const { width: bw, height: bh } = state.boardSize;
    const points = state.activeStroke.points;
    if (points.length > 1) {
      const prev = points[points.length - 2];
      const last = points[points.length - 1];
      ctx.ink.save();
      ctx.ink.strokeStyle = state.activeStroke.color;
      ctx.ink.lineWidth = state.activeStroke.width;
      ctx.ink.lineCap = 'round';
      ctx.ink.globalAlpha = state.activeStroke.alpha;
      ctx.ink.beginPath();
      ctx.ink.moveTo(prev.x * bw, prev.y * bh);
      ctx.ink.lineTo(last.x * bw, last.y * bh);
      ctx.ink.stroke();
      ctx.ink.restore();
    }
  }
  saveInk();
}

function finalizeStroke() {
  const stroke = state.activeStroke;
  if (stroke && ['line', 'rect', 'ellipse', 'arrow'].includes(stroke.tool)) {
    const [a, b] = stroke.points;
    if (dist(a.x, a.y, b.x, b.y) < 0.008) state.strokes = state.strokes.filter((s) => s !== stroke);
  }
  state.activeStroke = null;
  redrawInk();
}

function eraseAt(point) {
  const before = state.strokes.length;
  state.strokes = state.strokes.filter((stroke) => !stroke.points.some((p) => dist(p.x, p.y, point.x, point.y) < 0.03));
  if (state.strokes.length !== before) {
    redrawInk();
    saveInk();
  }
}

function saveInk() {
  state.pages[state.pageIndex] = state.strokes;
  saveJSON(STORAGE.pages, { pages: state.pages.slice(-12), index: state.pageIndex });
  saveJSON(STORAGE.ink, state.strokes.slice(-800));
}

function switchPage(delta) {
  if (!state.pages.length) return;
  finalizeStroke();
  state.pages[state.pageIndex] = state.strokes;
  state.pageIndex = (state.pageIndex + delta + state.pages.length) % state.pages.length;
  state.strokes = state.pages[state.pageIndex] || [];
  state.redo = [];
  redrawInk();
  saveInk();
  setText('pageReadout', `Page ${state.pageIndex + 1}/${state.pages.length}`);
}

function newPage() {
  finalizeStroke();
  state.pages[state.pageIndex] = state.strokes;
  state.pages.splice(state.pageIndex + 1, 0, []);
  state.pageIndex++;
  state.strokes = state.pages[state.pageIndex];
  state.redo = [];
  redrawInk();
  saveInk();
  setText('pageReadout', `Page ${state.pageIndex + 1}/${state.pages.length}`);
}

function undo() {
  const stroke = state.strokes.pop();
  if (!stroke) return;
  state.redo.push(stroke);
  redrawInk();
  saveInk();
}

function redo() {
  const stroke = state.redo.pop();
  if (!stroke) return;
  state.strokes.push(stroke);
  redrawInk();
  saveInk();
}

function drawOverlayCamera(detection) {
  const canvas = $('overlayCamera');
  const c = ctx.overlayCamera;
  if (!c) return;
  c.clearRect(0, 0, canvas.width, canvas.height);
  if (state.running && state.handCanvas) {
    c.drawImage(state.handCanvas, 0, 0, canvas.width, canvas.height);
  }
  const quad = state.detectedQuad?.corners;
  if (Array.isArray(quad) && quad.length === 4 && ($('showQuad')?.checked ?? true)) {
    c.strokeStyle = '#2457d6';
    c.lineWidth = 2;
    c.beginPath();
    quad.forEach(([x, y], i) => {
      const sx = x * canvas.width;
      const sy = y * canvas.height;
      if (i === 0) c.moveTo(sx, sy);
      else c.lineTo(sx, sy);
    });
    c.closePath();
    c.stroke();
    quad.forEach(([x, y]) => {
      c.fillStyle = '#2457d6';
      c.beginPath();
      c.arc(x * canvas.width, y * canvas.height, 5, 0, Math.PI * 2);
      c.fill();
    });
  }
  if (detection?.hand) {
    const pts = detection.hand.points;
    const links = [[0,1],[1,2],[2,3],[3,4],[0,5],[5,6],[6,7],[7,8],[5,9],[9,10],[10,11],[11,12],[9,13],[13,14],[14,15],[15,16],[13,17],[17,18],[18,19],[19,20],[0,17]];
    c.strokeStyle = 'rgba(52, 211, 153, 0.8)';
    c.lineWidth = 1.5;
    for (const [a, b] of links) {
      c.beginPath();
      c.moveTo(pts[a].nx * canvas.width, pts[a].ny * canvas.height);
      c.lineTo(pts[b].nx * canvas.width, pts[b].ny * canvas.height);
      c.stroke();
    }
    c.fillStyle = '#34d399';
    for (const p of pts) {
      c.beginPath();
      c.arc(p.nx * canvas.width, p.ny * canvas.height, 2.2, 0, Math.PI * 2);
      c.fill();
    }
  }
  if (detection) {
    const proc = $('proc');
    const x = (detection.raw[0] / proc.width) * canvas.width;
    const y = (detection.raw[1] / proc.height) * canvas.height;
    c.fillStyle = '#84cc16';
    c.beginPath();
    c.arc(x, y, 6, 0, Math.PI * 2);
    c.fill();
    c.strokeStyle = '#ffffff';
    c.lineWidth = 2;
    c.stroke();
  }
}

function updateBoardHint() {
  const hint = $('boardHint');
  if (!hint) return;
  hint.hidden = Boolean(state.detectedQuad) || Boolean(state.calibrating);
}

function updateReadouts(point, detection) {
  setText('pointReadout', `Point: ${(point.x * 100).toFixed(1)}%, ${(point.y * 100).toFixed(1)}%`);
  setText('calibrationReadout', state.calibration.homography
    ? `Calibration: ${state.calibration.source || 'saved'}`
    : 'Calibration: not saved');
  setText('hudMap', `Board: ${(point.x * 100).toFixed(1)},${(point.y * 100).toFixed(1)}`);
  const detail = detection ? (detection.source === 'mediapipe' ? 'mediapipe' : `${detection.blob.size}px`) : '';
  setText('hudTracker', `Tracker: ${detection ? `${(detection.kind === 'skin' ? 'finger' : detection.target)} ${(detection.confidence * 100) | 0}% · ${detail}` : 'lost'}`);
}

function updateHud() {
  setText('hudMode', `Mode: ${settings().mode}`);
  setText('hudFps', `FPS: ${state.fps.toFixed(0)}`);
  setText('hudControl', `Control: ${state.control.connected ? 'linked' : state.control.state}`);
  const aiPrefix = OFFLINE ? 'Vision' : 'AI';
  const aiLabel = state.detectedQuad ? `${aiPrefix}: ${state.detectedQuad.source || 'board'}` : `${aiPrefix}: idle`;
  setText('hudAi', aiLabel);
  const extra = $('hudExtra');
  if (extra) {
    extra.textContent = state.lastBoardPoint
      ? `${state.calibration.homography ? 'mapped' : 'uncalibrated'} · ${settings().latencyMs || 0}ms comp · ${state.control.rtt ? `${state.control.rtt}ms` : '—'}`
      : '';
  }
  if ($('fpsReadout')) $('fpsReadout').textContent = `FPS: ${state.fps.toFixed(0)}`;
  const statusbar = $('statusbar');
  if (statusbar) statusbar.style.display = settings().showHud ? '' : 'none';
}

function onControlEvent(type, point) {
  const useCalibration = state.calibration.homography;
  const target = point || state.lastBoardPoint;
  if (!target) return;
  if (!state.control.connected) {
    toast('Connect the device bridge to control the pointer', 'warning');
    return;
  }
  if ((type === 'click' || type === 'rightclick') && !isInsideBoard(target)) return;
  if (type === 'click') {
    state.control.move(target.x, target.y);
    setTimeout(() => state.control.click('left').catch(() => {}), 40);
    playClick();
    toast('Dwell click', 'success', 900);
  } else if (type === 'rightclick') {
    state.control.move(target.x, target.y);
    setTimeout(() => state.control.click('right').catch(() => {}), 40);
    playClick();
  } else if (type === 'scroll') {
    state.control.scroll(point.dy);
  }
  if (useCalibration) { /* calibrated mapping already applied */ }
}

function playClick() {
  if (!settings().clickSound) return;
  try {
    const audio = new (window.AudioContext || window.webkitAudioContext)();
    const osc = audio.createOscillator();
    const gain = audio.createGain();
    osc.frequency.value = 880;
    gain.gain.value = 0.04;
    osc.connect(gain).connect(audio.destination);
    osc.start();
    osc.stop(audio.currentTime + 0.05);
    setTimeout(() => audio.close(), 120);
  } catch { /* ignore */ }
}

function frameLoop(now) {
  requestAnimationFrame(frameLoop);
  if (document.hidden) return;
  try {
    const delta = now - state.lastFrameAt;
    state.lastFrameAt = now;
    if (delta > 0) {
      state.fpsSamples.push(1000 / delta);
      if (state.fpsSamples.length > 40) state.fpsSamples.shift();
      state.fps = state.fpsSamples.reduce((s, v) => s + v, 0) / state.fpsSamples.length;
    }
    if (!settings().reduceMotion || !state.running) {
      try {
        drawUnderlay();
      } catch (error) {
        reportRuntimeError(error, 'Underlay error');
      }
    }
    processFrame(now);
    if (state.calibrating) drawCalibrationOverlay();
    if (state.detectedQuad && !state.calibrating && ctx.overlay) drawBoardOutline();
  } catch (error) {
    reportRuntimeError(error, 'Frame error');
  }
}

function drawUnderlay() {
  const canvas = $('underlayCanvas');
  if (!ctx.underlay) return;
  if (!$('showUnderlay')?.checked || !state.running) {
    ctx.underlay.clearRect(0, 0, canvas.width, canvas.height);
    return;
  }
  ctx.underlay.globalAlpha = 0.35;
  let warped = false;
  if (state.calibration.homography && state.calibration.inverse) {
    try {
      warped = drawWarpedUnderlay(canvas);
    } catch (error) {
      reportRuntimeError(error, 'Underlay warp');
    }
  }
  if (!warped) drawFrameTo(canvas, settings().mirror);
  ctx.underlay.globalAlpha = 1;
}

function drawLaser(c, width, height) {
  const now = performance.now();
  state.laser = state.laser.filter((p) => now - p.t < 1400);
  for (const p of state.laser) {
    const alpha = clamp(1 - (now - p.t) / 1400, 0, 1);
    c.globalAlpha = alpha * 0.85;
    c.fillStyle = '#ef4444';
    c.beginPath();
    c.arc(p.x * width, p.y * height, 10 * alpha + 3, 0, Math.PI * 2);
    c.fill();
  }
  c.globalAlpha = 1;
}

function drawGrid(c, width, height) {
  if (!settings().grid) return;
  const step = settings().gridSize || 0.05;
  c.save();
  c.strokeStyle = 'rgba(255,255,255,0.35)';
  c.lineWidth = 1;
  c.setLineDash([3, 5]);
  for (let x = step; x < 1; x += step) {
    c.beginPath();
    c.moveTo(x * width, 0);
    c.lineTo(x * width, height);
    c.stroke();
  }
  for (let y = step; y < 1; y += step) {
    c.beginPath();
    c.moveTo(0, y * height);
    c.lineTo(width, y * height);
    c.stroke();
  }
  c.restore();
}

function drawBoardOutline() {
  const canvas = $('overlayCanvas');
  const c = ctx.overlay;
  c.clearRect(0, 0, canvas.width, canvas.height);
  drawLaser(c, canvas.width, canvas.height);
  if (!$('showQuad')?.checked) return;
  c.save();
  c.strokeStyle = 'rgba(36,87,214,0.5)';
  c.lineWidth = 3;
  c.strokeRect(2, 2, canvas.width - 4, canvas.height - 4);
  c.restore();
}

function drawCalibrationOverlay() {
  const canvas = $('overlayCanvas');
  const c = ctx.overlay;
  const snap = $('snap');
  c.clearRect(0, 0, canvas.width, canvas.height);
  if (!state.calibrationSnapshot) state.calibrationSnapshot = captureFrame(960)?.canvas;
  if (state.calibrationSnapshot && state.calibrationSnapshot.width) {
    c.drawImage(state.calibrationSnapshot, 0, 0, canvas.width, canvas.height);
    c.fillStyle = 'rgba(255,255,255,0.08)';
    c.fillRect(0, 0, canvas.width, canvas.height);
  }
  const corners = state.calibrationPoints || [];
  c.strokeStyle = '#2457d6';
  c.lineWidth = 3;
  if (corners.length) {
    c.beginPath();
    corners.forEach(([x, y], i) => {
      const sx = x * canvas.width;
      const sy = y * canvas.height;
      if (i === 0) c.moveTo(sx, sy);
      else c.lineTo(sx, sy);
    });
    if (corners.length === 4) c.closePath();
    c.stroke();
  }
  corners.forEach(([x, y], i) => {
    const sx = x * canvas.width;
    const sy = y * canvas.height;
    c.fillStyle = i === state.dragCorner ? '#84cc16' : '#2457d6';
    c.beginPath();
    c.arc(sx, sy, 11, 0, Math.PI * 2);
    c.fill();
    c.fillStyle = '#fff';
    c.font = 'bold 12px IBM Plex Sans, sans-serif';
    c.textAlign = 'center';
    c.textBaseline = 'middle';
    c.fillText(String(i + 1), sx, sy + 1);
  });
  const labels = ['top-left', 'top-right', 'bottom-right', 'bottom-left'];
  const hint = $('calibrationHint');
  hint.hidden = false;
  hint.textContent = corners.length < 4
    ? `Tap the ${labels[corners.length]} corner with the marker or click it (${corners.length}/4).`
    : 'Drag any handle to refine, then Apply calibration.';
}

function boardNormalizedFromEvent(event) {
  const rect = $('overlayCanvas').getBoundingClientRect();
  return [
    clamp((event.clientX - rect.left) / rect.width, 0, 1),
    clamp((event.clientY - rect.top) / rect.height, 0, 1),
  ];
}

function beginCalibration() {
  state.calibrating = true;
  state.dragCorner = -1;
  state.calibrationPoints = state.calibration.corners ? state.calibration.corners.map((p) => [...p]) : [];
  state.calibrationSnapshot = null;
  $('btnApplyCalibration').hidden = false;
  $('btnCancelCalibration').hidden = false;
  $('btnCalibrate').textContent = 'Recalibrate';
  setText('modeTitle', 'Calibrate board corners');
  updateBoardHint();
  toast('Tap or drag the four board corners', 'info');
}

function cancelCalibration() {
  state.calibrating = false;
  state.calibrationPoints = null;
  state.calibrationSnapshot = null;
  $('btnApplyCalibration').hidden = true;
  $('btnCancelCalibration').hidden = true;
  $('calibrationHint').hidden = true;
  updateBoardHint();
  setText('modeTitle', `${settings().mode[0].toUpperCase()}${settings().mode.slice(1)} mode`);
}

function applyCalibration() {
  const corners = state.calibrationPoints;
  if (!corners || corners.length !== 4) {
    toast('Four corners are required', 'warning');
    return;
  }
  state.calibration.setFromCameraQuad(corners, 'manual', 1);
  state.consensus.reset();
  state.detectedQuad = { corners, source: 'manual', score: 1 };
  cancelCalibration();
  updateBoardHint();
  redrawInk();
  toast('Calibration saved', 'success');
}

function onOverlayPointerDown(event) {
  if (!state.calibrating) return;
  const [x, y] = boardNormalizedFromEvent(event);
  const corners = state.calibrationPoints;
  const { width, height } = state.boardSize;
  let hit = -1;
  corners.forEach((corner, index) => {
    if (dist(corner[0] * width, corner[1] * height, x * width, y * height) < 26) hit = index;
  });
  if (hit >= 0) {
    state.dragCorner = hit;
  } else if (corners.length < 4) {
    corners.push([x, y]);
    state.dragCorner = corners.length - 1;
  }
  $('overlayCanvas').setPointerCapture?.(event.pointerId);
}

function onOverlayPointerMove(event) {
  if (!state.calibrating || state.dragCorner < 0) return;
  let [x, y] = boardNormalizedFromEvent(event);
  updateMagnifier(event.clientX, event.clientY);
  const snapImage = state.calibrationSnapshot
    ? state.calibrationSnapshot.getContext('2d').getImageData(0, 0, state.calibrationSnapshot.width, state.calibrationSnapshot.height)
    : null;
  if (snapImage && $('showQuad')?.checked) {
    const snapped = state.detector.snapPoint(snapImage, x * snapImage.width, y * snapImage.height);
    x = snapped[0] / snapImage.width;
    y = snapped[1] / snapImage.height;
  }
  state.calibrationPoints[state.dragCorner] = [x, y];
}

function onOverlayPointerUp() {
  state.dragCorner = -1;
  $('magnifier').classList.remove('show');
}

function updateMagnifier(clientX, clientY) {
  const mag = $('magnifier');
  const canvas = $('magnifierCanvas');
  const source = state.calibrationSnapshot || $('proc');
  if (!source || !source.width) return;
  const rect = $('overlayCanvas').getBoundingClientRect();
  const nx = (clientX - rect.left) / rect.width;
  const ny = (clientY - rect.top) / rect.height;
  const sx = nx * source.width;
  const sy = ny * source.height;
  const size = source.width * 0.12;
  const c = ctx.magnifier;
  c.clearRect(0, 0, canvas.width, canvas.height);
  c.drawImage(source, sx - size / 2, sy - size / 2, size, size, 0, 0, canvas.width, canvas.height);
  c.strokeStyle = '#2457d6';
  c.lineWidth = 2;
  c.beginPath();
  c.moveTo(canvas.width / 2, 0);
  c.lineTo(canvas.width / 2, canvas.height);
  c.moveTo(0, canvas.height / 2);
  c.lineTo(canvas.width, canvas.height / 2);
  c.stroke();
  mag.classList.add('show');
  mag.style.left = `${clamp(clientX - rect.left + 24, 8, rect.width - 176)}px`;
  mag.style.top = `${clamp(clientY - rect.top + 24, 8, rect.height - 176)}px`;
}

async function detectBoard(options = {}) {
  if (!state.running) {
    toast('Start the camera first', 'warning');
    return;
  }
  if (state.processing) return;
  state.processing = true;
  setText('aiState', 'working…');
  toast(options.silent ? 'Auto-detecting board…' : 'Detecting board…', 'info', 1800);
  try {
    const frame = captureFrame(960);
    if (!frame) throw new Error('No frame available');
    let quad = null;
    let provider = 'on-device';
    let score = 0;
    let aiResult = null;
    if (settings().aiEnabled && settings().aiOrder?.includes('nvidia')) {
      try {
        aiResult = await state.ai.detectBoardWithNvidia({
          dataUrl: frame.dataUrl,
          width: frame.width,
          height: frame.height,
        });
      } catch {
        aiResult = null;
      }
    }
    const result = state.detector.analyze(frame.image);
    if (result.found) {
      quad = orderNorm(result.quad, frame.image.width, frame.image.height);
      score = result.score;
      state.aiCandidates = (result.candidates || []).map((c) => ({ quad: orderNorm(c.quad, frame.image.width, frame.image.height), score: c.score }));
    }
    if (aiResult?.quad) {
      const aiQuad = orderNorm(aiResult.quad, 1, 1);
      const aiArea = polygonArea(aiQuad);
      const aiTouchesEdge = aiQuad.some(([x, y]) => x < 0.012 || x > 0.988 || y < 0.012 || y > 0.988);
      const aiConfidence = clamp(aiResult.confidence || 0.78, 0.2, 1);
      const localArea = quad ? polygonArea(quad) : 0;
      const localConfident = Boolean(quad) && score >= 0.18 && localArea >= 0.05;
      const aiPlausible = !aiTouchesEdge && aiArea >= 0.04 && aiArea <= 0.9 && aiConfidence >= 0.45;
      if (aiPlausible && !localConfident) {
        quad = aiQuad;
        provider = 'nvidia';
        score = aiConfidence;
      }
    }
    if (!quad) {
      setText('aiState', 'not found');
      toast('Board not found — try Calibrate', 'warning', 5000);
      return;
    }
    if (provider === 'on-device') {
      const consensus = state.consensus.push(ensureOrder(quad));
      if (consensus && consensus.count >= 2 && consensus.spread < 0.09) quad = consensus.corners;
    }
    state.detectedQuad = { corners: quad, source: provider, score };
    state.calibration.setFromCameraQuad(quad, provider, score);
    state.consensus.reset();
    updateBoardHint();
    if (!options.silent) toast(`Board detected · ${Math.round(score * 100)}%`, 'success');
    setText('aiState', `ready ${Math.round(score * 100)}%`);
    redrawInk();
  } catch (error) {
    setText('aiState', 'error');
    toast(`Board detection failed: ${error.message}`, 'error', 5000);
  } finally {
    state.processing = false;
  }
}

function orderNorm(quad, width, height) {
  const ordered = ensureOrder(quad.map(([x, y]) => [x / width, y / height]));
  return ordered;
}

function ensureOrder(quad) {
  const sums = quad.map((p) => p[0] + p[1]);
  const diffs = quad.map((p) => p[0] - p[1]);
  const tl = quad[sums.indexOf(Math.min(...sums))];
  const br = quad[sums.indexOf(Math.max(...sums))];
  const tr = quad[diffs.indexOf(Math.max(...diffs))];
  const bl = quad[diffs.indexOf(Math.min(...diffs))];
  return [tl, tr, br, bl];
}

function quadDistance(a, b) {
  const na = ensureOrder(a);
  const nb = ensureOrder(b);
  return na.reduce((sum, p, i) => sum + Math.hypot(p[0] - nb[i][0], p[1] - nb[i][1]), 0) / 4;
}

async function toggleRecording() {
  if (state.recorder.recording) {
    state.recorder.stop();
    return;
  }
  let stream = null;
  if ($('recordTarget').value === 'camera' && state.stream) {
    stream = state.stream;
  } else {
    stream = canvasToStream($('board'), settings().fps) || canvasToStream($('inkCanvas'), settings().fps);
  }
  if (!stream) {
    toast('Nothing to record yet', 'warning');
    return;
  }
  try {
    state.recorder.start(stream);
    $('btnRecord').classList.add('recording');
    $('btnRecord').textContent = 'Stop';
    toast('Recording started', 'success');
  } catch (error) {
    toast(`Recording failed: ${error.message}`, 'error');
  }
}

async function saveBoardPng() {
  const canvas = document.createElement('canvas');
  const { width, height } = state.boardSize;
  canvas.width = Math.round(width * 2);
  canvas.height = Math.round(height * 2);
  const c = canvas.getContext('2d');
  if ($('showUnderlay')?.checked) c.drawImage($('underlayCanvas'), 0, 0, canvas.width, canvas.height);
  c.drawImage($('inkCanvas'), 0, 0, canvas.width, canvas.height);
  canvas.toBlob((blob) => {
    downloadBlob(blob, `camboard-${Date.now()}.png`);
    toast('Board saved as PNG', 'success');
  });
}

function connectControl(options = {}) {
  const silent = options.silent === true;
  const native = state.control.nativeAvailable;
  let needsLocalHint = false;
  if (native) {
    setText('controlState', 'connecting');
    $('controlState').classList.remove('live');
    state.control.configure('', '');
  } else {
    const url = $('controlUrl').value.trim() || DEFAULTS.controlUrl;
    const token = $('controlToken').value.trim();
    state.settings.controlUrl = url;
    state.settings.controlToken = token;
    persistSettings();
    if (!token) {
      setText('controlState', 'offline');
      setText('controlInfo', 'Enter the pairing token printed by the agent console.');
      if (!silent) toast('Bridge: pairing token required', 'warning');
      return;
    }
    state.control.configure(url, token);
    needsLocalHint = typeof location !== 'undefined' && location.protocol === 'https:' && /^ws:\/\//i.test(url);
  }
  state.control.connect()
    .then((device) => {
      setText('controlState', 'linked');
      $('controlState').classList.add('live');
      if (native) {
        const screen = device.screen ? ` · ${device.screen.width}×${device.screen.height}` : '';
        setText('controlInfo', `Built-in Windows control is active${screen} — managed by CamBoard, no bridge or pairing token needed.`);
        if (device.backend === 'none') {
          if (!silent) toast('Built-in control connected without an input backend', 'warning', 6000);
        } else if (!silent) {
          toast('Built-in Windows control connected', 'success');
        }
        return;
      }
      const backend = device.backend ? ` · control: ${device.backend}` : '';
      setText('controlInfo', `Connected to ${device.host || 'device'}${device.screen ? ` · ${device.screen.width}×${device.screen.height}` : ''}${backend}`);
      if (device.backend === 'none') toast('Bridge connected, but no input backend is available', 'warning', 6000);
      else if (!silent) toast('Device bridge connected', 'success');
    })
    .catch((error) => {
      const hint = native
        ? ' Restart CamBoard to restore the built-in Windows control engine.'
        : needsLocalHint
          ? ' HTTPS pages block ws:// bridges. Open the local app served by the bridge at http://127.0.0.1:8080/ on this computer, or use a wss:// bridge URL.'
          : '';
      setText('controlState', 'offline');
      $('controlState').classList.remove('live');
      setText('controlInfo', `${error.message}${hint}`);
      if (!silent) toast(`Bridge: ${error.message}`, 'error');
    });
}

async function runControlAction(action) {
  try {
    if (action.startsWith('media:')) {
      const [, command] = action.split(':');
      await state.control.media(command);
    } else if (action.startsWith('volume:')) {
      const [, command] = action.split(':');
      await state.control.volume(command);
    } else if (action.startsWith('brightness:')) {
      const [, command] = action.split(':');
      await state.control.brightness(command);
    } else if (action === 'screenshot') {
      await state.control.screenshot();
    } else if (action === 'lock') {
      await state.control.lock();
    } else if (action === 'browser:fullscreen') {
      await state.browserDevice.goFullscreen(document.documentElement);
    } else if (action === 'browser:wake') {
      await state.browserDevice.keepAwake();
    } else if (action.startsWith('present:')) {
      const [, command] = action.split(':');
      const keyMap = { next: 'right', prev: 'left', black: 'b', start: 'f5', end: 'escape' };
      if (command === 'start') await state.control.keyTap('f5');
      else if (command === 'end') await state.control.keyTap('escape');
      else await state.control.keyTap(keyMap[command] || command);
    }
    toast(`${action} ✓`, 'success', 1200);
  } catch (error) {
    toast(`${action}: ${error.message}`, 'error');
  }
}

let assistantRetryTimer = null;
let assistantRun = 0;

function cancelAssistantRetry() {
  if (assistantRetryTimer) clearTimeout(assistantRetryTimer);
  assistantRetryTimer = null;
}

function scheduleAssistantRetry(seconds, attempt) {
  const button = $('btnAskAssistant');
  let remaining = Math.max(1, Math.ceil(seconds));
  const tick = () => {
    if (remaining > 0) {
      $('assistantAnswer').textContent = `Free AI is cooling down. Retrying automatically in ${remaining}s…`;
      setText('assistantState', `wait ${remaining}s`);
      remaining--;
      assistantRetryTimer = setTimeout(tick, 1000);
      return;
    }
    assistantRetryTimer = null;
    button.disabled = false;
    askSetupAssistant(attempt);
  };
  tick();
}

async function askSetupAssistant(attempt = 0) {
  const prompt = $('assistantPrompt').value.trim();
  if (!prompt) {
    toast('Type a question first', 'warning');
    return;
  }
  if (attempt === 0) {
    cancelAssistantRetry();
    assistantRun++;
  }
  const run = assistantRun;
  const button = $('btnAskAssistant');
  button.disabled = true;
  setText('assistantState', attempt ? 'retrying…' : 'thinking…');
  $('assistantAnswer').textContent = 'Thinking…';
  let retrying = false;
  try {
    const result = await state.ai.askAssistant(prompt);
    if (run !== assistantRun) return;
    if (result.text) {
      $('assistantAnswer').textContent = result.text;
      setText('assistantState', 'ready');
      toast('AI helper replied', 'success', 1800);
      return;
    }
    if (result.retryAfter > 0 && attempt === 0) {
      retrying = true;
      scheduleAssistantRetry(result.retryAfter, 1);
      return;
    }
    const message = result.error || 'No assistant provider available';
    $('assistantAnswer').textContent = `Could not get an answer: ${message}`;
    setText('assistantState', 'error');
    toast('AI helper could not answer', 'error', 5000);
  } catch (error) {
    if (run !== assistantRun) return;
    $('assistantAnswer').textContent = `AI helper failed: ${error.message}`;
    setText('assistantState', 'error');
    toast(`AI helper failed: ${error.message}`, 'error', 5000);
  } finally {
    if (!retrying && run === assistantRun) button.disabled = false;
  }
}

function applySettingsToUI() {
  const s = settings();
  state.tracker.sensitivity = s.threshold;
  state.tracker.minBlob = s.minBlob;
  state.tracker.kalman.r = s.smoothing;
  state.tracker.kalman.q = s.smoothing / 2;
  state.tracker.filterX.minCutoff = clamp(2.2 - s.smoothing * 7, 0.35, 2.2);
  state.tracker.filterY.minCutoff = state.tracker.filterX.minCutoff;
  $('threshold').value = s.threshold;
  setText('thresholdValue', Number(s.threshold).toFixed(2));
  $('minBlob').value = s.minBlob;
  setText('minBlobValue', s.minBlob);
  $('smoothing').value = s.smoothing;
  setText('smoothingValue', Number(s.smoothing).toFixed(2));
  $('color').value = s.color;
  $('width').value = s.width;
  setText('widthValue', s.width);
  $('btnMirror').classList.toggle('active', s.mirror);
  $('video').classList.toggle('mirrored', s.mirror);
  $('invertY').checked = s.invertY;
  $('resSelect').value = s.resolution;
  $('autoDetect').checked = s.autoDetect;
  const nativeControl = state.control.nativeAvailable;
  setText('controlHeading', nativeControl ? 'Device control' : 'Device control bridge');
  setText('controlHint', nativeControl
    ? 'Built-in Windows device control connects automatically — no bridge URL or pairing token is needed.'
    : 'Run python -m camboard --serve on the computer you want to control, then open http://127.0.0.1:8080/ on that same computer and copy the pairing token printed in its console.');
  $('bridgeManual').hidden = nativeControl;
  $('windowsAppCard').hidden = nativeControl;
  $('controlUrl').disabled = nativeControl;
  $('controlToken').disabled = nativeControl;
  $('controlUrl').value = nativeControl ? '' : s.controlUrl;
  $('controlToken').value = nativeControl ? '' : s.controlToken;
  if (nativeControl && state.control.state === 'idle') {
    setText('controlInfo', 'Built-in Windows control starts automatically with the app.');
  }
  $('livePointer').checked = s.livePointer !== false;
  $('setDwell').value = s.dwellMs;
  $('setRightClick').value = s.rightClickMs;
  $('setScrollZone').value = s.scrollZone;
  setText('setScrollZoneValue', s.scrollZone);
  $('setScrollSpeed').value = s.scrollSpeed;
  setText('setScrollSpeedValue', s.scrollSpeed);
  $('setFps').value = s.fps;
  setText('setFpsValue', s.fps);
  $('setAutoDetect').checked = s.autoDetect;
  $('setShowHud').checked = s.showHud;
  $('setClickSound').checked = s.clickSound;
  $('setReduceMotion').checked = s.reduceMotion;
  if ($('latencyMs')) $('latencyMs').value = s.latencyMs;
  if ($('showGrid')) $('showGrid').checked = s.grid;
  if ($('snapGrid')) $('snapGrid').checked = s.snap;
  if ($('gridSize')) $('gridSize').value = String(s.gridSize);
  if ($('toolSelect')) $('toolSelect').value = s.tool || 'pen';
  const aboutMode = OFFLINE ? 'Offline · on-device only' : 'NVIDIA AI · local processing';
  setText('aboutText', `CamBoard ${VERSION} · ${aboutMode} · ${state.calibration.homography ? 'calibrated' : 'not calibrated'}`);
  updateHud();
}

function bindSettingsInputs() {
  const bind = (id, key, transform = (v) => v) => {
    const element = $(id);
    if (!element) return;
    element.addEventListener('input', (event) => {
      const value = event.target.type === 'checkbox' ? event.target.checked : (event.target.type === 'range' || event.target.type === 'number' ? Number(event.target.value) : event.target.value);
      state.settings[key] = transform(value);
      persistSettings();
      applySettingsToUI();
    });
  };
  bind('threshold', 'threshold', (v) => clamp(v, 0.05, 0.95));
  bind('minBlob', 'minBlob', (v) => { state.tracker.minBlob = v; return v; });
  bind('smoothing', 'smoothing', (v) => { state.tracker.kalman.r = v; state.tracker.kalman.q = v / 2; return v; });
  bind('color', 'color');
  bind('width', 'width');
  bind('invertY', 'invertY');
  bind('resSelect', 'resolution');
  bind('autoDetect', 'autoDetect');
  bind('controlUrl', 'controlUrl');
  bind('controlToken', 'controlToken');
  bind('livePointer', 'livePointer');
  bind('setDwell', 'dwellMs');
  bind('setRightClick', 'rightClickMs');
  bind('setScrollZone', 'scrollZone');
  bind('setScrollSpeed', 'scrollSpeed');
  bind('setFps', 'fps');
  bind('setShowHud', 'showHud');
  bind('setClickSound', 'clickSound');
  bind('setReduceMotion', 'reduceMotion');
  $('setAutoDetect').addEventListener('change', (event) => { state.settings.autoDetect = event.target.checked; persistSettings(); applySettingsToUI(); });
  $('threshold').addEventListener('input', () => setText('thresholdValue', Number($('threshold').value).toFixed(2)));
  $('minBlob').addEventListener('input', () => setText('minBlobValue', $('minBlob').value));
  $('smoothing').addEventListener('input', () => setText('smoothingValue', Number($('smoothing').value).toFixed(2)));
  $('width').addEventListener('input', () => setText('widthValue', $('width').value));
  $('setScrollZone').addEventListener('input', () => setText('setScrollZoneValue', Number($('setScrollZone').value).toFixed(2)));
  $('setScrollSpeed').addEventListener('input', () => setText('setScrollSpeedValue', $('setScrollSpeed').value));
  $('setFps').addEventListener('input', () => setText('setFpsValue', $('setFps').value));
}

function setMode(mode) {
  state.settings.mode = mode;
  persistSettings();
  resetVirtualGestures(true);
  state.gestures.enabled = ['track', 'click', 'scroll'].includes(mode);
  state.gestures.reset();
  state.gestures.setPhase(mode === 'scroll' ? 'scroll' : 'idle');
  $$('.mode').forEach((b) => b.classList.toggle('active', b.dataset.mode === mode));
  setText('modeTitle', `${mode[0].toUpperCase()}${mode.slice(1)} mode`);
  finalizeStroke();
}

function bindControls() {
  $('btnStart').addEventListener('click', () => startCamera());
  $('btnPause').addEventListener('click', () => {
    state.paused = !state.paused;
    if (!state.paused) state.lastProcessAt = 0;
    $('btnPause').textContent = state.paused ? 'Resume' : 'Pause';
  });
  $('btnSwitchCamera').addEventListener('click', () => {
    const select = $('camSelect');
    const next = select.options[(select.selectedIndex + 1) % Math.max(select.options.length, 1)];
    if (next) startCamera(next.value);
  });
  $('camSelect').addEventListener('change', (event) => startCamera(event.target.value));
  $('btnMirror').addEventListener('click', () => {
    state.settings.mirror = !state.settings.mirror;
    persistSettings();
    applySettingsToUI();
  });
  $('btnLearn').addEventListener('click', () => {
    if (!state.running) {
      toast('Start the camera first', 'warning');
      return;
    }
    const frame = captureFrame(480);
    if (!frame) return;
    const proc = $('proc');
    const point = state.lastRawPoint;
    const cx = point ? point.x * proc.width : proc.width / 2;
    const cy = point ? point.y * proc.height : proc.height / 2;
    const target = learnTarget(getProcImageData(), cx, cy, 7);
    if (!target) {
      toast('No usable marker color there — aim a marker at the center or use Finger / skin', 'warning', 4200);
      return;
    }
    target.name = 'custom';
    state.customTarget = target;
    state.tracker.target = target;
    state.tracker.reset();
    state.lastRawPoint = null;
    saveJSON(STORAGE.target, target);
    populateTargets();
    $('targetSelect').value = 'custom';
    state.settings.target = 'custom';
    persistSettings();
    toast(`Learned marker color (hue ${target.h.toFixed(0)}°)`, 'success');
  });
  $('btnResetTracking').addEventListener('click', () => {
    state.settings.threshold = DEFAULTS.threshold;
    state.settings.minBlob = DEFAULTS.minBlob;
    state.settings.smoothing = DEFAULTS.smoothing;
    state.settings.target = 'finger';
    persistSettings();
    populateTargets();
    applySettingsToUI();
    toast('Tracking reset to finger defaults', 'success');
  });
  $('targetSelect').addEventListener('change', (event) => {
    state.settings.target = event.target.value;
    persistSettings();
    applyTargetPreset(event.target.value);
  });
  $$('.mode').forEach((button) => button.addEventListener('click', () => setMode(button.dataset.mode)));
  const toolbarActions = { undo: 'btnUndo', redo: 'btnRedo', clear: 'btnClear', save: 'btnSavePng' };
  $$('[data-toolbar-action]').forEach((button) => button.addEventListener('click', () => {
    const action = button.dataset.toolbarAction;
    if (action === 'restore') {
      window.chrome?.webview?.postMessage({ type: 'window', action: 'restore' });
      return;
    }
    $(toolbarActions[action])?.click();
  }));
  $('btnUndo').addEventListener('click', undo);
  $('btnRedo').addEventListener('click', redo);
  $('btnClear').addEventListener('click', () => {
    state.strokes = [];
    state.redo = [];
    redrawInk();
    saveInk();
  });
  $('btnSavePng').addEventListener('click', saveBoardPng);
  $('btnRecord').addEventListener('click', toggleRecording);
  $('btnCalibrate').addEventListener('click', () => (state.calibrating ? cancelCalibration() : beginCalibration()));
  $('btnApplyCalibration').addEventListener('click', applyCalibration);
  $('btnCancelCalibration').addEventListener('click', cancelCalibration);
  $('btnExportCal').addEventListener('click', () => {
    downloadText(state.calibration.export(), `camboard-calibration-${Date.now()}.json`);
    toast('Calibration exported', 'success');
  });
  $('importCalFile').addEventListener('change', async (event) => {
    const file = event.target.files?.[0];
    if (!file) return;
    try {
      const result = state.calibration.import(await file.text());
      toast(result.ok ? 'Calibration imported' : 'Imported but degenerate', result.ok ? 'success' : 'warning');
      redrawInk();
      applySettingsToUI();
    } catch (error) {
      toast(`Import failed: ${error.message}`, 'error');
    }
    event.target.value = '';
  });
  $('btnFullscreen').addEventListener('click', () => {
    if (document.fullscreenElement) document.exitFullscreen();
    else state.browserDevice.goFullscreen(document.documentElement);
  });
  $('btnDetectBoard').addEventListener('click', () => detectBoard());
  $('btnAskAssistant').addEventListener('click', () => askSetupAssistant());
  $$('[data-assistant-prompt]').forEach((button) => button.addEventListener('click', () => {
    $('assistantPrompt').value = button.dataset.assistantPrompt || '';
    askSetupAssistant();
  }));
  $('btnHud').addEventListener('click', () => { state.settings.showHud = !state.settings.showHud; persistSettings(); applySettingsToUI(); });
  $('btnHelp').addEventListener('click', () => openModal('helpModal'));
  $('btnSettings').addEventListener('click', () => openModal('settingsModal'));
  $('btnControlConnect').addEventListener('click', () => connectControl());
  $('btnControlDisconnect').addEventListener('click', () => {
    state.control.disconnect();
    setText('controlState', 'offline');
    $('controlState').classList.remove('live');
    setText('controlInfo', state.control.nativeAvailable ? 'Built-in Windows control paused — press Connect to re-enable it.' : 'Not connected.');
  });
  $$('[data-control]').forEach((button) => button.addEventListener('click', () => runControlAction(button.dataset.control)));
  $('btnType').addEventListener('click', async () => {
    try {
      await state.control.type($('typeText').value);
      toast('Text sent', 'success');
    } catch (error) { toast(error.message, 'error'); }
  });
  $('btnLaunch').addEventListener('click', async () => {
    try {
      await state.control.launch($('launchApp').value.trim());
      toast('Launch requested', 'success');
    } catch (error) { toast(error.message, 'error'); }
  });
  $('btnResetSettings').addEventListener('click', () => {
    state.settings = { ...DEFAULTS };
    persistSettings();
    applySettingsToUI();
    toast('Settings reset', 'success');
  });
  $('btnClearCalibration').addEventListener('click', () => {
    state.calibration.clear();
    state.detectedQuad = null;
    state.consensus.reset();
    updateBoardHint();
    toast('Calibration cleared', 'info');
    applySettingsToUI();
  });
  $('btnClearInk').addEventListener('click', () => { state.strokes = []; redrawInk(); saveInk(); });

  $('btnPagePrev')?.addEventListener('click', () => switchPage(-1));
  $('btnPageNext')?.addEventListener('click', () => switchPage(1));
  $('btnPageNew')?.addEventListener('click', newPage);
  $('latencyMs')?.addEventListener('input', (event) => { state.settings.latencyMs = clamp(Number(event.target.value) || 0, 0, 250); persistSettings(); });
  $('showGrid')?.addEventListener('change', (event) => { state.settings.grid = event.target.checked; persistSettings(); });
  $('snapGrid')?.addEventListener('change', (event) => { state.settings.snap = event.target.checked; persistSettings(); });
  $('gridSize')?.addEventListener('change', (event) => { state.settings.gridSize = Number(event.target.value); persistSettings(); });
  $('toolSelect')?.addEventListener('change', (event) => { state.settings.tool = event.target.value; persistSettings(); });

  const overlay = $('overlayCanvas');
  overlay.addEventListener('pointerdown', onOverlayPointerDown);
  overlay.addEventListener('pointermove', onOverlayPointerMove);
  overlay.addEventListener('pointerup', onOverlayPointerUp);
  overlay.addEventListener('pointercancel', onOverlayPointerUp);

  state.gestures.addEventListener('click', (event) => onControlEvent('click', event.detail));
  state.gestures.addEventListener('rightclick', (event) => onControlEvent('rightclick', event.detail));
  state.gestures.addEventListener('scroll', (event) => onControlEvent('scroll', event.detail));
  state.control.addEventListener('status', () => {
    setText('controlState', state.control.connected ? 'linked' : state.control.state);
  });
  state.recorder.addEventListener('tick', (event) => { $('btnRecord').textContent = `Stop ${formatDuration(event.detail.duration)}`; });
  state.recorder.addEventListener('stop', (event) => {
    $('btnRecord').classList.remove('recording');
    $('btnRecord').textContent = 'Record';
    downloadBlob(event.detail.blob, `camboard-${Date.now()}.webm`);
    toast('Recording saved', 'success');
  });
  window.addEventListener('resize', debounce(resizeCanvases, 160));
  window.addEventListener('orientationchange', () => setTimeout(resizeCanvases, 300));
  document.addEventListener('pointerdown', ensureBackgroundAudio, { once: true });
  document.addEventListener('keydown', ensureBackgroundAudio, { once: true });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) {
      startBackgroundLoop();
    } else {
      stopBackgroundLoop();
      if (state.running) $('video')?.play().catch(() => {});
    }
  });
}

function bindShortcuts() {
  document.addEventListener('keydown', (event) => {
    if (event.target.matches('input, select, textarea')) return;
    const key = event.key.toLowerCase();
    if (['1', '2', '3', '4', '5'].includes(key)) setMode(['track', 'draw', 'erase', 'click', 'scroll'][Number(key) - 1]);
    else if (key === ' ') { event.preventDefault(); $('btnPause').click(); }
    else if (key === 'c') { if (!state.calibrating) beginCalibration(); }
    else if (key === 'd') detectBoard();
    else if (key === 'l') $('btnLearn').click();
    else if (key === 'z' && !event.shiftKey) undo();
    else if (key === 'z' && event.shiftKey) redo();
    else if (key === 'h') $('btnHud').click();
    else if (key === '?' || (key === '/' && event.shiftKey)) openModal('helpModal');
    else if (key === ',') openModal('settingsModal');
    else if (key === 'f') $('btnFullscreen').click();
    else if (key === 'r') toggleRecording();
    else if (key === 'g') { state.settings.grid = !state.settings.grid; persistSettings(); applySettingsToUI(); }
    else if (key === 'n' && event.shiftKey) newPage();
    else if (key === 'n') switchPage(1);
    else if (key === 'p') switchPage(-1);
    else if (key === 'escape' && state.calibrating) cancelCalibration();
  });
}

function applyOfflineMode() {
  if (!OFFLINE) return;
  $('aiHelperCard')?.setAttribute('hidden', '');
  const privacy = $('privacyNote');
  if (privacy) privacy.textContent = 'On-device vision runs locally inside this offline CamBoard app. No camera frames or questions leave the device.';
  const boardHint = $('boardDetectHint');
  if (boardHint) boardHint.textContent = 'Finds the board outline using on-device vision and local calibration. No network connection is used.';
  setText('aiState', 'on-device');
  const helpBoard = $('helpBoardText');
  if (helpBoard) helpBoard.textContent = 'Board detection runs automatically with on-device vision. Use Calibrate if you want to fine-tune the corners manually.';
  const helpPrivacy = $('helpPrivacyText');
  if (helpPrivacy) helpPrivacy.textContent = 'The offline Windows app runs entirely on-device and makes no network requests.';
}

function registerServiceWorker() {
  if (OFFLINE) return;
  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.register('/web/sw.js').then(() => {}).catch(() => {});
  }
}

function init() {
  const savedPages = loadJSON(STORAGE.pages, null);
  if (savedPages && Array.isArray(savedPages.pages) && savedPages.pages.length) {
    state.pages = savedPages.pages.map((p) => (Array.isArray(p) ? p : []));
    state.pageIndex = clamp(savedPages.index | 0, 0, state.pages.length - 1);
    state.strokes = state.pages[state.pageIndex] || [];
  } else {
    state.pages = [Array.isArray(state.strokes) ? state.strokes : []];
    state.pageIndex = 0;
  }
  setText('pageReadout', `Page ${state.pageIndex + 1}/${state.pages.length}`);
  populateTargets();
  wireModals();
  bindControls();
  bindSettingsInputs();
  bindShortcuts();
  applyOfflineMode();
  applySettingsToUI();
  setMode(settings().mode);
  resizeCanvases();
  redrawInk();
  state.tracker.kalman.r = settings().smoothing;
  state.tracker.kalman.q = settings().smoothing / 2;
  state.tracker.filterX.minCutoff = clamp(2.2 - settings().smoothing * 7, 0.35, 2.2);
  state.tracker.filterY.minCutoff = state.tracker.filterX.minCutoff;
  state.tracker.minBlob = settings().minBlob;
  if (state.calibration.corners) state.detectedQuad = { corners: state.calibration.corners, source: state.calibration.source, score: state.calibration.score };
  updateBoardHint();
  enumerateDevices();
  if (state.tracker.target?.kind === 'skin') ensureHandTracker();
  requestAnimationFrame(frameLoop);
  registerServiceWorker();
  if (state.control.nativeAvailable) connectControl({ silent: true });
  updateHud();
  toast('CamBoard ready — start the camera', 'info', 2600);
}

window.addEventListener('error', (event) => {
  reportRuntimeError(event.error || new Error(event.message || 'Script error'), 'Script error');
});
window.addEventListener('unhandledrejection', (event) => {
  reportRuntimeError(event.reason || new Error('Unhandled rejection'), 'Promise error');
});

try {
  init();
} catch (error) {
  reportRuntimeError(error, 'Startup error');
  requestAnimationFrame(frameLoop);
}
