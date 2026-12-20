export const STORAGE = {
  settings: 'camboard.settings.v2',
  calibration: 'camboard.calibration.v2',
  ink: 'camboard.ink.v2',
  target: 'camboard.target.v2',
  pages: 'camboard.pages.v1',
};

export const OFFLINE = (() => {
  try {
    return new URLSearchParams(globalThis.location?.search || '').has('offline');
  } catch {
    return false;
  }
})();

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
  aiEnabled: !OFFLINE,
  aiOrder: OFFLINE ? [] : ['nvidia', 'ollama', 'pollinations'],
  ollamaBase: 'http://127.0.0.1:11434',
  ollamaModel: 'llava',
  pollinationsBase: 'https://text.pollinations.ai',
  pollinationsModel: 'openai',
  nvidiaProxy: '/web/api/nvidia.php',
  nvidiaModel: 'nvidia/nemotron-3.5-super-vl-120b-a12b',
  dwellMs: 900,
  rightClickMs: 1800,
  scrollZone: 0.18,
  scrollSpeed: 220,
  target: 'finger',
  controlUrl: 'ws://127.0.0.1:8765',
  controlToken: '',
  livePointer: true,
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
    let changed = false;
    if (base.grid) { base.grid = false; changed = true; }
    if (!base.trackerMigrated) {
      if (base.target === 'red') base.target = 'finger';
      base.trackerMigrated = true;
      changed = true;
    }
    if (!base.trackerMigratedV2) {
      if (base.target === 'custom') base.target = 'finger';
      base.trackerMigratedV2 = true;
      changed = true;
    }
    if ('pollinationsKey' in base) { delete base.pollinationsKey; changed = true; }
    if ('puterModel' in base) { delete base.puterModel; changed = true; }
    if (base.pollinationsBase !== 'https://text.pollinations.ai') { base.pollinationsBase = 'https://text.pollinations.ai'; changed = true; }
    if (base.pollinationsModel !== 'openai') { base.pollinationsModel = 'openai'; changed = true; }
    if (!base.nvidiaMigratedV1) {
      base.aiOrder = ['nvidia', 'ollama', 'pollinations'];
      base.nvidiaProxy = '/web/api/nvidia.php';
      base.nvidiaModel = 'nvidia/nemotron-3.5-super-vl-120b-a12b';
      base.nvidiaMigratedV1 = true;
      changed = true;
    }
    if (!base.nvidiaProxy) { base.nvidiaProxy = '/web/api/nvidia.php'; changed = true; }
    if (!base.nvidiaModel) { base.nvidiaModel = 'nvidia/nemotron-3.5-super-vl-120b-a12b'; changed = true; }
    if (OFFLINE) {
      if (base.aiEnabled) { base.aiEnabled = false; changed = true; }
      if (!Array.isArray(base.aiOrder) || base.aiOrder.length) { base.aiOrder = []; changed = true; }
    }
    if (changed && raw && typeof localStorage !== 'undefined') localStorage.setItem(STORAGE.settings, JSON.stringify(base));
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

export const VERSION = '0.4.21';
