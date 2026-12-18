import test from 'node:test';
import assert from 'node:assert/strict';
import { parseQuadJSON, parseTipJSON } from '../js/ai.js';

test('parseQuadJSON reads normalized corners', () => {
  const result = parseQuadJSON('{"corners":[[0.1,0.1],[0.9,0.12],[0.88,0.9],[0.12,0.88]],"confidence":0.8}', 1000, 800);
  assert.ok(result);
  assert.equal(result.quad.length, 4);
  assert.ok(Math.abs(result.quad[0][0] - 0.1) < 1e-9);
  assert.equal(result.confidence, 0.8);
});

test('parseQuadJSON converts pixel coordinates', () => {
  const result = parseQuadJSON('[[100,80],[900,90],[880,700],[120,690]]', 1000, 800);
  assert.ok(result);
  assert.ok(Math.abs(result.quad[0][1] - 0.1) < 0.02);
});

test('parseQuadJSON tolerates code fences and prose', () => {
  const text = 'Here you go:\n```json\n{"points":[[0.2,0.2],[0.8,0.2],[0.8,0.8],[0.2,0.8]]}\n```';
  const result = parseQuadJSON(text, 100, 100);
  assert.ok(result);
  assert.equal(result.quad.length, 4);
});

test('parseQuadJSON rejects empty or degenerate answers', () => {
  assert.equal(parseQuadJSON('{"corners":[],"confidence":0}', 100, 100), null);
  assert.equal(parseQuadJSON('{"corners":[[0.5,0.5],[0.5,0.5],[0.5,0.5],[0.5,0.5]]}', 100, 100), null);
  assert.equal(parseQuadJSON('no json here', 100, 100), null);
});

import {
  AIProviderManager,
  assistantOrder,
  normalizedOrder,
  pollinationsUrl,
  pollinationsModelsUrl,
  pollinationsPayload,
} from '../js/ai.js';

test('assistantOrder keeps Pollinations selectable in priority order', () => {
  assert.deepEqual(assistantOrder(['pollinations', 'ollama', 'puter']), ['pollinations', 'ollama']);
  assert.deepEqual(assistantOrder(['ollama', 'puter', 'pollinations']), ['ollama', 'pollinations']);
  assert.deepEqual(assistantOrder(['puter']), []);
  assert.deepEqual(normalizedOrder(['pollinations', 'unknown', 'pollinations']), ['pollinations']);
});

test('Pollinations uses the keyless Classic route and default model', () => {
  assert.equal(pollinationsUrl(), 'https://text.pollinations.ai/openai');
  assert.equal(pollinationsUrl('https://text.pollinations.ai/'), 'https://text.pollinations.ai/openai');
  assert.equal(pollinationsUrl('https://gen.pollinations.ai/'), 'https://gen.pollinations.ai/v1/chat/completions');
  assert.equal(pollinationsModelsUrl(), 'https://text.pollinations.ai/models');
  assert.equal(pollinationsModelsUrl('https://gen.pollinations.ai/'), 'https://gen.pollinations.ai/text/models');
  assert.deepEqual(pollinationsPayload('', 'system', 'question'), {
    model: 'openai',
    messages: [
      { role: 'system', content: 'system' },
      { role: 'user', content: 'question' },
    ],
  });
});

test('askAssistant uses Pollinations Classic without a key or auth header', async () => {
  const originalFetch = globalThis.fetch;
  let captured = null;
  globalThis.fetch = async (url, options = {}) => {
    captured = { url: String(url), options };
    return new Response(JSON.stringify({ choices: [{ message: { content: 'Use a dark board background.' } }] }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  };
  try {
    const manager = new AIProviderManager({ aiOrder: ['pollinations'] });
    const result = await manager.askAssistant('How do I improve contrast?');
    assert.equal(result.provider, 'pollinations');
    assert.equal(result.text, 'Use a dark board background.');
    assert.equal(captured.url, 'https://text.pollinations.ai/openai');
    assert.equal(captured.options.headers.Authorization, undefined);
    const body = JSON.parse(captured.options.body);
    assert.equal(body.model, 'openai');
    assert.equal(body.messages.at(-1).content, 'How do I improve contrast?');
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('askAssistant reports free-pollinations cooldown and retry seconds', async () => {
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async () => new Response(JSON.stringify({
    error: { code: 'FREE_LIMIT', message: 'Free limit reached: 1 reply every 45 seconds per network.' },
  }), {
    status: 402,
    headers: { 'Content-Type': 'application/json', 'Retry-After': '33' },
  });
  try {
    const manager = new AIProviderManager({ aiOrder: ['pollinations'] });
    const result = await manager.askAssistant('Help');
    assert.equal(result.provider, 'none');
    assert.match(result.error, /HTTP 402/);
    assert.match(result.error, /Free limit reached/);
    assert.match(result.error, /retry in 33s/);
    assert.equal(result.retryAfter, 33);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('detectBoard skips Pollinations because it has no vision', async () => {
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async () => { throw new Error('network should not be called'); };
  try {
    const manager = new AIProviderManager({ aiOrder: ['pollinations'] });
    const result = await manager.detectBoard({ dataUrl: 'data:image/png;base64,AA==', width: 100, height: 100 });
    assert.equal(result.quad, null);
    assert.equal(result.provider, 'builtin');
    assert.deepEqual(result.errors, []);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('parseTipJSON accepts normalized and pixel fingertips with fences', () => {
  const normalized = parseTipJSON('```json\n{"fingertip":[0.42,0.31],"confidence":0.9}\n```', 640, 360);
  assert.ok(normalized);
  assert.ok(Math.abs(normalized.point[0] - 0.42) < 1e-9);
  assert.ok(Math.abs(normalized.point[1] - 0.31) < 1e-9);
  assert.equal(normalized.normalized, true);
  const pixel = parseTipJSON('{"point":[320,180],"confidence":0.7}', 640, 360);
  assert.ok(pixel);
  assert.ok(Math.abs(pixel.point[0] - 0.5) < 1e-9);
  assert.ok(Math.abs(pixel.point[1] - 0.5) < 1e-9);
  assert.equal(pixel.normalized, false);
});

test('parseTipJSON rejects empty or zero-confidence answers', () => {
  assert.equal(parseTipJSON('{"fingertip":[],"confidence":0}', 640, 360), null);
  assert.equal(parseTipJSON('{"fingertip":[100,100],"confidence":0}', 640, 360), null);
  assert.equal(parseTipJSON('no json', 640, 360), null);
});

test('NVIDIA vision goes through the server proxy and returns corners', async () => {
  const originalFetch = globalThis.fetch;
  const calls = [];
  globalThis.fetch = async (url, options = {}) => {
    calls.push({ url: String(url), options });
    if (!options.body) {
      return new Response(JSON.stringify({ ok: true }), { status: 200, headers: { 'Content-Type': 'application/json' } });
    }
    const body = JSON.parse(options.body);
    const prompt = body.messages[0].content.find((part) => part.type === 'text').text;
    const content = prompt.includes('outermost corners')
      ? '{"corners":[[60,50],[590,55],[580,310],[70,305]],"confidence":0.86}'
      : '{"fingertip":[200,80],"confidence":0.82}';
    return new Response(JSON.stringify({ choices: [{ message: { content } }] }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  };
  try {
    const manager = new AIProviderManager({ aiOrder: ['nvidia'] });
    const detected = await manager.detectBoard({ dataUrl: 'data:image/jpeg;base64,AA==', width: 640, height: 360 });
    assert.equal(detected.provider, 'nvidia');
    assert.equal(detected.quad.length, 4);
    assert.ok(Math.abs(detected.quad[0][0] - 60 / 640) < 1e-9);
    const located = await manager.locateFinger({
      dataUrl: 'data:image/jpeg;base64,AA==', width: 640, height: 360,
      board: detected.quad,
    });
    assert.equal(located.provider, 'nvidia');
    assert.ok(Math.abs(located.point[0] - 200 / 640) < 1e-9);
    assert.ok(Math.abs(located.point[1] - 80 / 360) < 1e-9);
    const posts = calls.filter((c) => c.options.method === 'POST');
    assert.equal(posts.length, 2);
    assert.equal(posts[0].url, '/web/api/nvidia.php');
    assert.equal(posts[0].options.headers.Authorization, undefined);
    const body = JSON.parse(posts[0].options.body);
    assert.equal(body.model, 'nvidia/nemotron-3.5-super-vl-120b-a12b');
    const fingerPrompt = JSON.parse(posts[1].options.body).messages[0].content.find((part) => part.type === 'text').text;
    assert.match(fingerPrompt, /outer corner pixels/);
  } finally {
    globalThis.fetch = originalFetch;
  }
});
