import { orderQuad, clamp, quadQuality, polygonArea } from './geometry.js?v=0.4.17';

const QUAD_PROMPT = (w, h) => `You are a precise computer-vision assistant. The image is a camera view of a projector screen or whiteboard.
Locate the four outermost corners of the board surface (not the room, walls or table).
Return ONLY minified JSON of the form {"corners":[[x,y],[x,y],[x,y],[x,y]],"confidence":0-1} where x,y are pixel coordinates in a ${w}x${h} image.
Order: top-left, top-right, bottom-right, bottom-left. If no board is visible return {"corners":[],"confidence":0}.`;

const FINGER_PROMPT = (w, h) => `You are a precise pointing-hand detector. The image is a camera view of a person near an interactive board. Locate the pointing fingertip: the tip of the human index finger that is pointing toward the board or screen.
Ignore faces, heads, hair, necks, shoulders, torsos, arms, resting hands, and the camera itself. Never return a nose, chin, forehead or body part as the fingertip.
Return ONLY minified JSON of the form {"fingertip":[x,y],"confidence":0-1} where x,y are pixel coordinates in this ${w}x${h} image. If no pointing finger is visible return {"fingertip":[],"confidence":0}.`;

export function parseQuadJSON(text, width, height) {
  if (!text) return null;
  const cleaned = String(text).replace(/```json/gi, '').replace(/```/g, '').trim();
  let parsed = null;
  try {
    parsed = JSON.parse(cleaned);
  } catch {
    const match = cleaned.match(/\{[\s\S]*\}/);
    if (match) {
      try { parsed = JSON.parse(match[0]); } catch { parsed = null; }
    }
    if (!parsed) {
      const arr = cleaned.match(/\[[\s\S]*\]/);
      if (arr) {
        try { parsed = { corners: JSON.parse(arr[0]) }; } catch { parsed = null; }
      }
    }
  }
  if (!parsed) return null;
  const corners = Array.isArray(parsed) ? parsed : (parsed.corners || parsed.points || parsed.quad);
  if (!Array.isArray(corners) || corners.length !== 4) return null;
  const pts = corners.map((p) => {
    if (Array.isArray(p)) return [Number(p[0]), Number(p[1])];
    if (p && typeof p === 'object') return [Number(p.x), Number(p.y)];
    return [NaN, NaN];
  });
  if (pts.some(([x, y]) => !Number.isFinite(x) || !Number.isFinite(y))) return null;
  const maxCoord = Math.max(...pts.flat());
  const normalized = maxCoord <= 1.5;
  const scaled = pts.map(([x, y]) => (normalized ? [x, y] : [x / width, y / height]));
  const clamped = scaled.map(([x, y]) => [clamp(x, 0, 1), clamp(y, 0, 1)]);
  const quad = orderQuad(clamped);
  const area = polygonArea(quad);
  if (area < 0.04 || area > 0.995) return null;
  return { quad, confidence: Number(parsed.confidence) || 0.6, normalized };
}

export function parseTipJSON(text, width, height) {
  if (!text) return null;
  const cleaned = String(text).replace(/```json/gi, '').replace(/```/g, '').trim();
  let parsed = null;
  try {
    parsed = JSON.parse(cleaned);
  } catch {
    const match = cleaned.match(/\{[\s\S]*\}/);
    if (match) {
      try { parsed = JSON.parse(match[0]); } catch { parsed = null; }
    }
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return null;
  const point = parsed.fingertip || parsed.point || parsed.tip;
  if (!Array.isArray(point) || point.length !== 2) return null;
  let x = Number(point[0]);
  let y = Number(point[1]);
  if (!Number.isFinite(x) || !Number.isFinite(y)) return null;
  const normalized = x <= 1.5 && y <= 1.5 && x >= 0 && y >= 0;
  if (!normalized) {
    x /= width;
    y /= height;
  }
  x = clamp(x, 0, 1);
  y = clamp(y, 0, 1);
  const rawConfidence = Number(parsed.confidence);
  const confidence = Number.isFinite(rawConfidence) ? clamp(rawConfidence, 0, 1) : 0.65;
  if (confidence <= 0) return null;
  return { point: [x, y], confidence, normalized };
}

function dataUrlToBase64(dataUrl) {
  return dataUrl.includes(',') ? dataUrl.split(',')[1] : dataUrl;
}

async function fetchWithTimeout(url, options = {}, timeout = 12000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  try {
    return await fetch(url, { ...options, signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

export const HARDCODED_FALLBACK = { id: 'builtin', label: 'On-device detector', keyless: true, vision: true };
export const POLLINATIONS_MODEL = 'openai';
export const POLLINATIONS_BASE = 'https://text.pollinations.ai';
export const PROVIDER_IDS = ['nvidia', 'ollama', 'pollinations'];
export const NVIDIA_MODEL = 'nvidia/nemotron-3.5-super-vl-120b-a12b';
export const NVIDIA_PROXY = '/web/api/nvidia.php';

export function normalizedOrder(order) {
  const source = Array.isArray(order) && order.length ? order : ['nvidia', 'ollama', 'pollinations'];
  return [...new Set(source.filter((id) => PROVIDER_IDS.includes(id)))];
}

export function assistantOrder(order) {
  return normalizedOrder(order).filter((id) => id === 'nvidia' || id === 'ollama' || id === 'pollinations');
}

function pollinationsBase(base) {
  return String(base || POLLINATIONS_BASE).replace(/\/+$/, '');
}

function isLegacyPollinations(base) {
  return /(^|\/\/)text\.pollinations\.ai($|\/|:)/i.test(String(base || ''));
}

export function pollinationsUrl(base = POLLINATIONS_BASE) {
  const root = pollinationsBase(base);
  return isLegacyPollinations(root) ? `${root}/openai` : `${root}/v1/chat/completions`;
}

export function pollinationsModelsUrl(base = POLLINATIONS_BASE) {
  const root = pollinationsBase(base);
  return /(^|\/\/)gen\.pollinations\.ai($|\/|:)/i.test(root) ? `${root}/text/models` : `${root}/models`;
}

export function pollinationsPayload(model, system, prompt) {
  return {
    model: model || POLLINATIONS_MODEL,
    messages: [
      { role: 'system', content: system },
      { role: 'user', content: prompt },
    ],
  };
}

function assistantText(body) {
  const content = body?.choices?.[0]?.message?.content ?? body?.message?.content ?? body?.text ?? '';
  if (Array.isArray(content)) return content.map((part) => part?.text || part?.content || '').join('');
  return typeof content === 'string' ? content : '';
}

async function pollinationsError(res) {
  let detail = '';
  try {
    const raw = await res.text();
    if (raw) {
      try {
        const parsed = JSON.parse(raw);
        detail = parsed?.error?.message || parsed?.message || raw;
      } catch {
        detail = raw;
      }
    }
  } catch { /* ignore */ }
  detail = String(detail).replace(/\s+/g, ' ').trim().slice(0, 260);
  const header = Number(res.headers?.get?.('retry-after'));
  let retryAfter = Number.isFinite(header) && header > 0 ? Math.ceil(header) : 0;
  if (!retryAfter) {
    const match = detail.match(/retry after\s+(\d+)\s*s/i);
    if (match) retryAfter = Number(match[1]);
  }
  const retry = retryAfter || res.headers?.get?.('retry-after');
  const hint = retry ? `retry in ${retry}s` : '';
  const message = detail ? `HTTP ${res.status}: ${detail}${hint ? ` (${hint})` : ''}` : `HTTP ${res.status}${hint ? ` (${hint})` : ''}`;
  return { message, retryAfter, status: res.status };
}

export class AIProviderManager {
  constructor(settings = {}) {
    this.settings = settings;
    this.ollamaBase = settings.ollamaBase || 'http://127.0.0.1:11434';
    this.ollamaModel = settings.ollamaModel || 'llava';
    this.pollinationsBase = settings.pollinationsBase || POLLINATIONS_BASE;
    this.pollinationsModel = settings.pollinationsModel || POLLINATIONS_MODEL;
    this.nvidiaProxy = settings.nvidiaProxy || NVIDIA_PROXY;
    this.nvidiaModel = settings.nvidiaModel || NVIDIA_MODEL;
    this.nvidiaCheck = null;
    this.status = new Map();
  }

  nvidiaProxyUrl(health = false) {
    const root = String(this.nvidiaProxy || NVIDIA_PROXY);
    if (!health) return root;
    return root + (root.includes('?') ? '&' : '?') + 'health=1';
  }

  async nvidiaAvailable(force = false) {
    const now = Date.now();
    if (!force && this.nvidiaCheck && now - this.nvidiaCheck.at < 12000) return this.nvidiaCheck.ok;
    let ok = false;
    try {
      const res = await fetchWithTimeout(this.nvidiaProxyUrl(true), { cache: 'no-store' }, 3500);
      if (res.ok) {
        const body = await res.json();
        ok = body?.ok === true;
      }
    } catch {
      ok = false;
    }
    this.nvidiaCheck = { ok, at: now };
    this.status.set('nvidia', ok);
    return ok;
  }

  async callNvidia(messages, { maxTokens = 320, temperature = 0.1, timeout = 22000 } = {}) {
    const res = await fetchWithTimeout(this.nvidiaProxyUrl(), {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: this.nvidiaModel,
        messages,
        max_tokens: maxTokens,
        temperature,
      }),
    }, timeout);
    let body = null;
    let raw = '';
    try {
      raw = await res.text();
      body = raw ? JSON.parse(raw) : null;
    } catch { /* handled below */ }
    if (!res.ok) {
      const detail = body?.error?.message || body?.error || raw || `HTTP ${res.status}`;
      this.nvidiaCheck = { ok: false, at: Date.now() };
      throw new Error(`NVIDIA ${res.status}: ${String(detail).slice(0, 200)}`);
    }
    const text = assistantText(body);
    if (!text) {
      this.nvidiaCheck = { ok: false, at: Date.now() };
      throw new Error('NVIDIA returned an empty reply');
    }
    this.nvidiaCheck = { ok: true, at: Date.now() };
    return text;
  }

  async ollamaAvailable() {
    try {
      const res = await fetchWithTimeout(`${this.ollamaBase}/api/tags`, {}, 2500);
      if (!res.ok) return false;
      const body = await res.json();
      const models = (body.models || []).map((m) => m.name);
      this.ollamaModels = models;
      if (models.length && !models.some((m) => m.startsWith(this.ollamaModel))) {
        const vision = models.find((m) => /llava|vision|moondream|minicpm|qwen.*vl|gemma3/i.test(m));
        if (vision) this.ollamaModel = vision;
      }
      return models.length > 0;
    } catch {
      return false;
    }
  }

  async pollinationsAvailable() {
    try {
      const res = await fetchWithTimeout(pollinationsModelsUrl(this.pollinationsBase), {}, 3500);
      return res.ok;
    } catch {
      return false;
    }
  }

  async providersStatus() {
    const [nvidia, ollama, pollinations] = await Promise.all([
      this.nvidiaAvailable(true),
      this.ollamaAvailable(),
      this.pollinationsAvailable(),
    ]);
    this.status.set('nvidia', nvidia);
    this.status.set('ollama', ollama);
    this.status.set('pollinations', pollinations);
    this.status.set('builtin', true);
    return { nvidia, ollama, pollinations, builtin: true };
  }

  async askNvidia(prompt, system) {
    try {
      const text = await this.callNvidia([
        { role: 'system', content: system },
        { role: 'user', content: prompt },
      ], { maxTokens: 360, temperature: 0.2, timeout: 18000 });
      return { text, provider: 'nvidia' };
    } catch (error) {
      return { error: error.message };
    }
  }

  async detectBoardWithNvidia({ dataUrl, width, height }) {
    const text = await this.callNvidia([{
      role: 'user',
      content: [
        { type: 'text', text: QUAD_PROMPT(width, height) },
        { type: 'image_url', image_url: { url: dataUrl } },
      ],
    }], { maxTokens: 220, temperature: 0 });
    const quad = parseQuadJSON(text, width, height);
    if (!quad) throw new Error('NVIDIA returned no usable corners');
    return { ...quad, provider: 'nvidia' };
  }

  async locateFingerWithNvidia({ dataUrl, width, height, board = null }) {
    let prompt = FINGER_PROMPT(width, height);
    if (Array.isArray(board) && board.length === 4) {
      const corners = board
        .map(([x, y]) => `[${Math.round(Number(x) * width)},${Math.round(Number(y) * height)}]`)
        .join(',');
      prompt += `\nThe board is a large screen/whiteboard whose outer corner pixels are [${corners}]. The pointing fingertip is aimed toward this board; prefer that pointing hand over any other skin region.`;
    }
    const text = await this.callNvidia([{
      role: 'user',
      content: [
        { type: 'text', text: prompt },
        { type: 'image_url', image_url: { url: dataUrl } },
      ],
    }], { maxTokens: 100, temperature: 0 });
    const tip = parseTipJSON(text, width, height);
    if (!tip) throw new Error('NVIDIA returned no usable fingertip');
    return { ...tip, provider: 'nvidia' };
  }

  async locateFinger(request) {
    const order = normalizedOrder(this.settings.aiOrder);
    if (!order.includes('nvidia')) return { point: null, provider: 'none' };
    try {
      const result = await this.locateFingerWithNvidia(request);
      return result;
    } catch (error) {
      return { point: null, provider: 'nvidia', error: error.message };
    }
  }

  async detectBoardWithOllama({ dataUrl, width, height }) {
    const body = {
      model: this.ollamaModel,
      prompt: QUAD_PROMPT(width, height),
      images: [dataUrlToBase64(dataUrl)],
      stream: false,
      format: 'json',
      options: { temperature: 0 },
    };
    const res = await fetchWithTimeout(`${this.ollamaBase}/api/generate`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    }, 45000);
    if (!res.ok) throw new Error(`Ollama ${res.status}`);
    const payload = await res.json();
    const quad = parseQuadJSON(payload.response, width, height);
    if (!quad) throw new Error('Ollama returned no usable corners');
    return { ...quad, provider: `ollama:${this.ollamaModel}` };
  }

  async detectBoard(request) {
    const order = normalizedOrder(this.settings.aiOrder);
    const errors = [];
    for (const candidate of order) {
      try {
        if (candidate === 'nvidia') {
          if (await this.nvidiaAvailable()) return await this.detectBoardWithNvidia(request);
        }
        if (candidate === 'ollama' && (await this.ollamaAvailable())) return await this.detectBoardWithOllama(request);
      } catch (error) {
        errors.push(`${candidate}: ${error.message}`);
      }
    }
    return { quad: null, provider: 'builtin', errors };
  }

  async askOllama(prompt, system) {
    if (!(await this.ollamaAvailable())) return { error: 'unavailable' };
    try {
      const res = await fetchWithTimeout(`${this.ollamaBase}/api/chat`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          model: this.ollamaModel,
          stream: false,
          messages: [{ role: 'system', content: system }, { role: 'user', content: prompt }],
        }),
      }, 45000);
      if (!res.ok) return { error: `HTTP ${res.status}` };
      const body = await res.json();
      const text = assistantText(body);
      if (!text) return { error: 'empty reply' };
      return { text, provider: `ollama:${this.ollamaModel}` };
    } catch (error) {
      return { error: error.message };
    }
  }

  async askPollinations(prompt, system) {
    try {
      const res = await fetchWithTimeout(pollinationsUrl(this.pollinationsBase), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(pollinationsPayload(this.pollinationsModel, system, prompt)),
      }, 30000);
      if (!res.ok) {
        const info = await pollinationsError(res);
        return { error: info.message, retryAfter: info.retryAfter, status: info.status };
      }
      const body = await res.json();
      const text = assistantText(body);
      if (!text) return { error: 'empty reply' };
      return { text, provider: 'pollinations' };
    } catch (error) {
      return { error: error.message };
    }
  }

  async askAssistant(prompt, system = 'You are the CamBoard setup assistant. Answer briefly and practically.') {
    const order = assistantOrder(this.settings.aiOrder);
    if (!order.length) return { text: '', provider: 'none', error: 'No AI helper available.' };
    const errors = [];
    let retryAfter = 0;
    for (const candidate of order) {
      const result = candidate === 'nvidia'
        ? await this.askNvidia(prompt, system)
        : candidate === 'pollinations'
          ? await this.askPollinations(prompt, system)
          : await this.askOllama(prompt, system);
      if (result.text) return result;
      if (result.retryAfter) retryAfter = Math.max(retryAfter, result.retryAfter);
      errors.push(`${candidate}: ${result.error || 'failed'}`);
    }
    return { text: '', provider: 'none', error: errors.join('; ') || 'No assistant provider available', retryAfter };
  }
}

export function scoreAIQuad(quad) {
  const quality = quadQuality(quad);
  return { ...quality, score: quality.score };
}
