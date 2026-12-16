import { orderQuad, clamp, quadQuality, polygonArea } from './geometry.js';

const QUAD_PROMPT = (w, h) => `You are a precise computer-vision assistant. The image is a camera view of a projector screen or whiteboard.
Locate the four outermost corners of the board surface (not the room, walls or table).
Return ONLY minified JSON of the form {"corners":[[x,y],[x,y],[x,y],[x,y]],"confidence":0-1} where x,y are pixel coordinates in a ${w}x${h} image.
Order: top-left, top-right, bottom-right, bottom-left. If no board is visible return {"corners":[],"confidence":0}.`;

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

export const HARDCODED_FALLBACK = { id: 'builtin', label: 'On-device vision (built-in)', keyless: true, vision: true };

export class AIProviderManager {
  constructor(settings = {}) {
    this.settings = settings;
    this.ollamaBase = settings.ollamaBase || 'http://127.0.0.1:11434';
    this.ollamaModel = settings.ollamaModel || 'llava';
    this.pollinationsBase = settings.pollinationsBase || 'https://text.pollinations.ai';
    this.status = new Map();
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

  async puterAvailable() {
    return typeof window !== 'undefined' && !!window.puter && !!window.puter.ai;
  }

  async providersStatus() {
    const [ollama, puter] = await Promise.all([this.ollamaAvailable(), this.puterAvailable()]);
    this.status.set('ollama', ollama);
    this.status.set('puter', puter);
    this.status.set('builtin', true);
    this.status.set('pollinations', true);
    return { ollama, puter, builtin: true, pollinations: true };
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

  async detectBoardWithPuter({ dataUrl, width, height }) {
    const prompt = QUAD_PROMPT(width, height);
    const response = await window.puter.ai.chat(prompt, {
      model: this.settings.puterModel || 'gpt-4o',
      image: { url: dataUrl },
    });
    const text = typeof response === 'string' ? response : response?.message?.content || response?.text || JSON.stringify(response);
    const quad = parseQuadJSON(text, width, height);
    if (!quad) throw new Error('Puter returned no usable corners');
    return { ...quad, provider: 'puter' };
  }

  async detectBoard(request) {
    const order = this.settings.aiOrder || ['ollama', 'puter'];
    const errors = [];
    for (const candidate of order) {
      try {
        if (candidate === 'ollama' && (await this.ollamaAvailable())) return await this.detectBoardWithOllama(request);
        if (candidate === 'puter' && (await this.puterAvailable())) return await this.detectBoardWithPuter(request);
      } catch (error) {
        errors.push(`${candidate}: ${error.message}`);
      }
    }
    return { quad: null, provider: 'builtin', errors };
  }

  async askAssistant(prompt, system = 'You are the CamBoard setup assistant. Answer briefly and practically.') {
    if (await this.ollamaAvailable()) {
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
        if (res.ok) {
          const body = await res.json();
          return { text: body.message?.content || '', provider: `ollama:${this.ollamaModel}` };
        }
      } catch { /* fall through */ }
    }
    try {
      const res = await fetchWithTimeout(`${this.pollinationsBase}/openai`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          model: 'openai',
          messages: [{ role: 'system', content: system }, { role: 'user', content: prompt }],
        }),
      }, 30000);
      if (!res.ok) throw new Error(`Pollinations ${res.status}`);
      const body = await res.json();
      return { text: body.choices?.[0]?.message?.content || '', provider: 'pollinations' };
    } catch (error) {
      return { text: '', provider: 'none', error: error.message };
    }
  }
}

export function scoreAIQuad(quad) {
  const quality = quadQuality(quad);
  return { ...quality, score: quality.score };
}
