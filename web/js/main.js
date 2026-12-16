import {
  $, $$, setText, toast, debounce, formatDuration,
  openModal, wireModals, fitCanvas,
} from './ui.js';
import { DEFAULTS, loadSettings, saveSettings, loadJSON, saveJSON, STORAGE, RESOLUTIONS, VERSION } from './config.js';
import { Calibration } from './calibration.js';
import { BoardDetector } from './detector.js';
import { MarkerTracker, DEFAULT_TARGETS, learnTarget } from './tracker.js';
import { AIProviderManager } from './ai.js';
import { DeviceController, BrowserDevice } from './control.js';
import { GestureEngine } from './gestures.js';
import { Recorder, canvasToStream, snapshotFromCanvas, downloadBlob, downloadText } from './recorder.js';
import { clamp, dist } from './geometry.js';
import { QuadConsensus, snapPoint, predictPoint, confidenceGate } from './precision.js';

const state = {
  settings: loadSettings(),
  detector: new BoardDetector(),
  tracker: new MarkerTracker({ minBlob: loadSettings().minBlob }),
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
  lostFrames: 0,
  fps: 0,
  fpsSamples: [],
  lastFrameAt: performance.now(),
  lastProcessAt: 0,
  processing: false,
  pointerLocked: false,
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

function settings() {
  return state.settings;
}

function persistSettings() {
  saveSettings(state.settings);
}

function applyTargetPreset(name) {
  if (name === 'custom' && state.customTarget) state.tracker.target = state.customTarget;
  else {
    const preset = DEFAULT_TARGETS.find((t) => t.name === name);
    if (preset) state.tracker.target = preset;
  }
  setText('targetSelect', '');
}

function populateTargets() {
  const select = $('targetSelect');
  select.innerHTML = '';
  for (const target of DEFAULT_TARGETS) {
    const option = document.createElement('option');
    option.value = target.name;
    option.textContent = target.name[0].toUpperCase() + target.name.slice(1);
    select.appendChild(option);
  }
  if (state.customTarget) {
    const option = document.createElement('option');
    option.value = 'custom';
    option.textContent = 'Custom (learned)';
    select.appendChild(option);
  }
  select.value = state.settings.target || 'red';
  applyTargetPreset(select.value);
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
    $('video').srcObject = state.stream;
    await $('video').play().catch(() => {});
    state.running = true;
    $('statusPill').classList.add('live');
    setText('statusText', 'Camera connected');
    setText('cameraState', 'live');
    $('btnStart').textContent = 'Restart';
    await enumerateDevices();
    if (deviceId) {
      state.settings.deviceId = deviceId;
      persistSettings();
    }
    if (settings().autoDetect && !state.calibration.homography) {
      setTimeout(() => detectBoard({ silent: true }), 700);
    }
    toast('Camera started', 'success');
  } catch (error) {
    setText('statusText', 'Camera permission needed');
    $('statusPill').classList.remove('live');
    toast(`Camera unavailable: ${error.message}`, 'error', 6000);
  }
}

function stopCamera() {
  state.stream?.getTracks().forEach((track) => track.stop());
  state.stream = null;
  state.running = false;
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
  return {
    canvas,
    dataUrl: canvas.toDataURL('image/jpeg', quality),
    image: getProcImageData(),
    width: canvas.width,
    height: canvas.height,
  };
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

function getProcImageData() {
  return ctx.proc.getImageData(0, 0, $('proc').width, $('proc').height);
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
  const wrap = preview.parentElement.getBoundingClientRect();
  fitCanvas(preview, wrap.width, wrap.height);
  ctx.overlayCamera = preview.getContext('2d');
  const proc = $('proc');
  proc.getContext('2d', { willReadFrequently: true });
  ctx.proc = proc.getContext('2d', { willReadFrequently: true });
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
  if (progress > 0 && ['click', 'scroll'].includes(settings().mode)) {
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

function processFrame(now) {
  if (!state.running || state.paused) return;
  if (now - state.lastProcessAt < 1000 / Math.max(settings().fps, 10)) return;
  const dt = (now - state.lastProcessAt) / 1000;
  state.lastProcessAt = now;
  ensureProcSize();
  const proc = $('proc');
  if (!drawFrameTo(proc, settings().mirror)) return;
  const image = ctx.proc.getImageData(0, 0, proc.width, proc.height);
  const roi = state.tracker.gate.roi(proc.width, proc.height);
  const detection = state.tracker.detect(image, state.tracker.target, roi);
  setText('trackState', detection ? `tracking ${(detection.confidence * 100) | 0}%` : 'searching');
  $('confidenceFill').style.width = `${(state.tracker.confidence * 100).toFixed(0)}%`;

  if (!detection || !confidenceGate(detection.confidence, 0.12)) {
    state.lostFrames++;
    if (state.lostFrames > 6) onTrackingLost();
    moveCrosshair(null);
    updateHud();
    drawOverlayCamera(detection || null);
    return;
  }
  state.lostFrames = 0;
  const velocity = [(detection.velocity?.[0] || 0) / proc.width, (detection.velocity?.[1] || 0) / proc.height];
  let raw = { x: detection.x / proc.width, y: detection.y / proc.height };
  raw = predictPoint(raw, velocity, settings().latencyMs || 0);
  raw.x = clamp(raw.x, 0, 1);
  raw.y = clamp(raw.y, 0, 1);
  state.lastRawPoint = raw;
  state.gestures.update(raw, now);

  let boardPoint = { x: raw.x, y: raw.y, calibrated: false };
  if (state.calibration.homography) boardPoint = state.calibration.project(raw);
  if (settings().invertY) boardPoint.y = 1 - boardPoint.y;
  if (settings().snap) boardPoint = snapPoint(boardPoint, settings().gridSize || 0.05);
  state.lastBoardPoint = boardPoint;

  if (settings().mode === 'draw' && $('toolSelect')?.value === 'laser') {
    state.laser.push({ x: boardPoint.x, y: boardPoint.y, t: now });
    if (state.laser.length > 40) state.laser.shift();
  }
  moveCrosshair(boardPoint);
  drawOverlayCamera(detection);
  handleMode(boardPoint, dt);
  updateReadouts(boardPoint, detection);
  updateHud();
}

function onTrackingLost() {
  if (state.activeStroke) {
    finalizeStroke();
  }
  state.gestures.reset();
}

function handleMode(point) {
  const mode = settings().mode;
  if (state.calibrating) return;
  if (!isInsideBoard(point)) return;
  if (mode === 'draw') appendStroke(point);
  else if (mode === 'erase') eraseAt(point);
}

function isInsideBoard(point) {
  if (!state.calibration.corners) return point.x >= 0 && point.x <= 1 && point.y >= 0 && point.y <= 1;
  return state.calibration.isInsideBoard(point, 0.01);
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
    if (dist(last.x, last.y, point.x, point.y) < 0.004) return;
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
  const quad = state.detectedQuad;
  if (quad && ($('showQuad')?.checked ?? true)) {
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

function updateReadouts(point, detection) {
  setText('pointReadout', `Point: ${(point.x * 100).toFixed(1)}%, ${(point.y * 100).toFixed(1)}%`);
  setText('calibrationReadout', state.calibration.homography
    ? `Calibration: ${state.calibration.source || 'saved'}`
    : 'Calibration: not saved');
  setText('hudMap', `Board: ${(point.x * 100).toFixed(1)},${(point.y * 100).toFixed(1)}`);
  setText('hudTracker', `Tracker: ${detection ? `${(detection.confidence * 100) | 0}% · ${detection.blob.size}px` : 'lost'}`);
}

function updateHud() {
  setText('hudMode', `Mode: ${settings().mode}`);
  setText('hudFps', `FPS: ${state.fps.toFixed(0)}`);
  setText('hudControl', `Control: ${state.control.connected ? 'linked' : state.control.state}`);
  const aiLabel = state.detectedQuad ? `AI: ${state.detectedQuad.source || 'board'}` : 'AI: idle';
  setText('hudAi', aiLabel);
  const extra = $('hudExtra');
  if (extra) {
    extra.textContent = state.lastBoardPoint
      ? `${state.calibration.homography ? 'mapped' : 'uncalibrated'} · ${settings().latencyMs || 0}ms comp · ${state.control.rtt ? `${state.control.rtt}ms` : '—'}`
      : '';
  }
  if ($('fpsReadout')) $('fpsReadout').textContent = `FPS: ${state.fps.toFixed(0)}`;
  if (!settings().showHud) $('.statusbar').style.display = 'none';
  else $('.statusbar').style.display = '';
}

function onControlEvent(type, point) {
  const useCalibration = state.calibration.homography;
  const target = point || state.lastBoardPoint;
  if (!target) return;
  if (!state.control.connected) {
    toast('Connect the device bridge to control the pointer', 'warning');
    return;
  }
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
  const delta = now - state.lastFrameAt;
  state.lastFrameAt = now;
  if (delta > 0) {
    state.fpsSamples.push(1000 / delta);
    if (state.fpsSamples.length > 40) state.fpsSamples.shift();
    state.fps = state.fpsSamples.reduce((s, v) => s + v, 0) / state.fpsSamples.length;
  }
  if (!settings().reduceMotion || !state.running) drawUnderlay();
  processFrame(now);
  if (state.calibrating) drawCalibrationOverlay();
  if (state.detectedQuad && !state.calibrating && ctx.overlay) drawBoardOutline();
}

function drawUnderlay() {
  const canvas = $('underlayCanvas');
  if (!ctx.underlay) return;
  if (!$('showUnderlay')?.checked || !state.running) {
    ctx.underlay.clearRect(0, 0, canvas.width, canvas.height);
    return;
  }
  ctx.underlay.globalAlpha = 0.35;
  drawFrameTo(canvas, settings().mirror);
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
  drawGrid(c, canvas.width, canvas.height);
  drawLaser(c, canvas.width, canvas.height);
  if (!$('showQuad')?.checked) return;
  const quad = state.detectedQuad.corners.map(([x, y]) => [x * canvas.width, y * canvas.height]);
  c.strokeStyle = 'rgba(36,87,214,0.75)';
  c.setLineDash([8, 6]);
  c.lineWidth = 2;
  c.beginPath();
  quad.forEach(([x, y], i) => (i === 0 ? c.moveTo(x, y) : c.lineTo(x, y)));
  c.closePath();
  c.stroke();
  c.setLineDash([]);
  if (settings().showCandidates && state.aiCandidates.length) {
    c.setLineDash([4, 4]);
    c.strokeStyle = 'rgba(132,204,22,0.6)';
    state.aiCandidates.forEach((candidate) => {
      c.beginPath();
      candidate.quad.forEach(([x, y], i) => {
        const sx = x * canvas.width;
        const sy = y * canvas.height;
        if (i === 0) c.moveTo(sx, sy);
        else c.lineTo(sx, sy);
      });
      c.closePath();
      c.stroke();
    });
    c.setLineDash([]);
  }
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
  $('boardHint').hidden = true;
  toast('Tap or drag the four board corners', 'info');
}

function cancelCalibration() {
  state.calibrating = false;
  state.calibrationPoints = null;
  state.calibrationSnapshot = null;
  $('btnApplyCalibration').hidden = true;
  $('btnCancelCalibration').hidden = true;
  $('calibrationHint').hidden = true;
  $('boardHint').hidden = false;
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
  toast(options.silent ? 'Auto-detecting board…' : 'Detecting board with AI…', 'info', 1800);
  try {
    const frame = captureFrame(960);
    if (!frame) throw new Error('No frame available');
    let quad = null;
    let provider = 'builtin';
    let aiError = '';
    if (settings().aiEnabled) {
      const result = await state.ai.detectBoard({ dataUrl: frame.dataUrl, width: frame.width, height: frame.height });
      if (result.quad) {
        quad = result.quad;
        provider = result.provider;
      } else if (result.errors?.length) {
        aiError = result.errors.join('; ');
      }
    }
    let score = 0;
    if (quad) {
      const pixelQuad = quad.map(([x, y]) => [x * frame.width, y * frame.height]);
      const refined = state.detector.analyze(frame.image);
      score = 0.6;
      if (refined.found) {
        state.aiCandidates = [refined, ...(refined.candidates || []).map((c) => ({ quad: c.quad, score: c.score }))];
        const aiQuality = Math.max(0, 1 - quadDistance(quad, refined.quad));
        if (aiQuality > 0.55) {
          quad = orderNorm(refined.quad, frame.width, frame.height);
          score = refined.score;
        }
      }
    } else {
      const result = state.detector.analyze(frame.image);
      if (result.found) {
        quad = orderNorm(result.quad, frame.width, frame.height);
        score = result.score;
        provider = 'builtin';
        state.aiCandidates = (result.candidates || []).map((c) => ({ quad: orderNorm(c.quad, frame.width, frame.height), score: c.score }));
      }
    }
    if (!quad) {
      setText('aiState', 'not found');
      toast(aiError ? `Board not found (${aiError})` : 'Board not found — try Calibrate', 'warning', 5000);
      return;
    }
    const consensus = state.consensus.push(ensureOrder(quad));
    if (consensus && consensus.count >= 2 && consensus.spread < 0.09) quad = consensus.corners;
    state.detectedQuad = { corners: quad, source: provider, score };
    state.calibration.setFromCameraQuad(quad, provider, score);
    if (!options.silent) toast(`Board detected via ${provider} · ${Math.round(score * 100)}%`, 'success');
    setText('aiState', `${provider} ${Math.round(score * 100)}%`);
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

function connectControl() {
  state.settings.controlUrl = $('controlUrl').value.trim();
  state.settings.controlToken = $('controlToken').value;
  persistSettings();
  state.control.configure(state.settings.controlUrl, state.settings.controlToken);
  state.control.connect()
    .then((device) => {
      setText('controlState', 'linked');
      $('controlState').classList.add('live');
      setText('controlInfo', `Connected to ${device.host || 'device'}${device.screen ? ` · ${device.screen.width}×${device.screen.height}` : ''}`);
      toast('Device bridge connected', 'success');
    })
    .catch((error) => {
      setText('controlState', 'offline');
      setText('controlInfo', error.message);
      toast(`Bridge: ${error.message}`, 'error');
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

function loadPuter() {
  if (window.puter) {
    toast('Puter.js already available', 'info');
    return;
  }
  const script = document.createElement('script');
  script.src = 'https://js.puter.com/v2/';
  script.onload = () => toast('Puter.js vision ready (keyless)', 'success');
  script.onerror = () => toast('Could not load Puter.js', 'error');
  document.head.appendChild(script);
}

async function testProviders() {
  setText('aiState', 'testing…');
  const status = await state.ai.providersStatus();
  const parts = Object.entries(status).map(([k, v]) => `${k}: ${v ? 'ready' : 'off'}`);
  setText('aiStatus', parts.join(' · '));
  setText('aiState', 'ready');
  toast(`Providers — ${parts.join(', ')}`, 'info', 4200);
}

function applySettingsToUI() {
  const s = settings();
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
  $('invertY').checked = s.invertY;
  $('resSelect').value = s.resolution;
  $('aiEnabled').checked = s.aiEnabled;
  $('aiProvider').value = (s.aiOrder || []).join(',');
  $('ollamaBase').value = s.ollamaBase;
  $('ollamaModel').value = s.ollamaModel;
  $('autoDetect').checked = s.autoDetect;
  $('controlUrl').value = s.controlUrl;
  $('controlToken').value = s.controlToken;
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
  setText('aboutText', `CamBoard ${VERSION} · keyless AI · local processing · ${state.calibration.homography ? 'calibrated' : 'not calibrated'}`);
  updateHud();
}

function bindSettingsInputs() {
  const bind = (id, key, transform = (v) => v) => {
    $(id).addEventListener('input', (event) => {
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
  bind('aiEnabled', 'aiEnabled');
  bind('aiProvider', 'aiOrder', (v) => v.split(','));
  bind('ollamaBase', 'ollamaBase', (v) => { state.ai.ollamaBase = v; return v; });
  bind('ollamaModel', 'ollamaModel', (v) => { state.ai.ollamaModel = v; return v; });
  bind('autoDetect', 'autoDetect');
  bind('controlUrl', 'controlUrl');
  bind('controlToken', 'controlToken');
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
  state.gestures.enabled = mode === 'click' || mode === 'scroll';
  state.gestures.setPhase(mode === 'scroll' ? 'scroll' : 'idle');
  $$('.mode').forEach((b) => b.classList.toggle('active', b.dataset.mode === mode));
  setText('modeTitle', `${mode[0].toUpperCase()}${mode.slice(1)} mode`);
  finalizeStroke();
}

function bindControls() {
  $('btnStart').addEventListener('click', () => startCamera());
  $('btnPause').addEventListener('click', () => {
    state.paused = !state.paused;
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
      toast('Could not sample a bright marker there', 'warning');
      return;
    }
    target.name = 'custom';
    state.customTarget = target;
    state.tracker.target = target;
    saveJSON(STORAGE.target, target);
    populateTargets();
    $('targetSelect').value = 'custom';
    state.settings.target = 'custom';
    persistSettings();
    toast(`Learned marker color (hue ${target.h.toFixed(0)}°)`, 'success');
  });
  $('targetSelect').addEventListener('change', (event) => {
    state.settings.target = event.target.value;
    persistSettings();
    applyTargetPreset(event.target.value);
  });
  $$('.mode').forEach((button) => button.addEventListener('click', () => setMode(button.dataset.mode)));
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
  $('btnTestAi').addEventListener('click', testProviders);
  $('btnLoadPuter').addEventListener('click', loadPuter);
  $('btnHud').addEventListener('click', () => { state.settings.showHud = !state.settings.showHud; persistSettings(); applySettingsToUI(); });
  $('btnHelp').addEventListener('click', () => openModal('helpModal'));
  $('btnSettings').addEventListener('click', () => openModal('settingsModal'));
  $('btnControlConnect').addEventListener('click', connectControl);
  $('btnControlDisconnect').addEventListener('click', () => { state.control.disconnect(); setText('controlState', 'offline'); $('controlState').classList.remove('live'); });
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
  document.addEventListener('visibilitychange', () => { if (!document.hidden && state.running) startCamera(); });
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

function registerServiceWorker() {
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
  enumerateDevices();
  requestAnimationFrame(frameLoop);
  registerServiceWorker();
  updateHud();
  toast('CamBoard ready — start the camera', 'info', 2600);
}

init();
