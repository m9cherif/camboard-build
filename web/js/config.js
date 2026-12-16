export const STORAGE = {
  settings: 'camboard.settings.v2',
  calibration: 'camboard.calibration.v2',
  ink: 'camboard.ink.v2',
  target: 'camboard.target.v2',
  pages: 'camboard.pages.v1',
};

export const DEFAULTS = {
  mode: 'track',
  tool: 'pen',
  threshold: 0.35,
  minBlob: 4,
  smoothing: 0.18,
  mirror: true,
  color: '#e11d48',
  width: 4,
  resolution: '1280x720',
  deviceId: '',
  fps: 30,
  aiEnabled: true,
  aiOrder: ['ollama', 'puter'],
  ollamaBase: 'http://127.0.0.1:11434',
  ollamaModel: 'llava',
  pollinationsBase: 'https://text.pollinations.ai',
  puterModel: 'gpt-4o',
  dwellMs: 900,
  rightClickMs: 1800,
  scrollZone: 0.18,
  scrollSpeed: 220,
  target: 'red',
  controlUrl: '',
  controlToken: '',
  autoDetect: true,
  showHud: true,
  showCandidates: false,
  clickSound: true,
  invertY: false,
  reduceMotion: false,
  latencyMs: 24,
  snap: false,
  gridSize: 0.05,
  grid: false,
};

export function loadSettings() {
  const base = { ...DEFAULTS };
  try {
    const raw = typeof localStorage !== 'undefined' ? localStorage.getItem(STORAGE.settings) : null;
    if (raw) Object.assign(base, JSON.parse(raw));
  } catch { /* ignore */ }
  return base;
}

export function saveSettings(settings) {
  try {
    if (typeof localStorage !== 'undefined') localStorage.setItem(STORAGE.settings, JSON.stringify(settings));
  } catch { /* ignore */ }
}

export function loadJSON(key, fallback = null) {
  try {
    const raw = typeof localStorage !== 'undefined' ? localStorage.getItem(key) : null;
    return raw ? JSON.parse(raw) : fallback;
  } catch {
    return fallback;
  }
}

export function saveJSON(key, value) {
  try {
    if (typeof localStorage !== 'undefined') localStorage.setItem(key, JSON.stringify(value));
  } catch { /* ignore */ }
}

export const RESOLUTIONS = {
  '640x480': { width: 640, height: 480 },
  '1280x720': { width: 1280, height: 720 },
  '1920x1080': { width: 1920, height: 1080 },
};

export const VERSION = '0.3.0';
