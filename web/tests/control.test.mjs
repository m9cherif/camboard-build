import test from 'node:test';
import assert from 'node:assert/strict';
import { DeviceController } from '../js/control.js';

class FakeSocket {
  static OPEN = 1;
  static instances = [];
  constructor(url) {
    this.url = url;
    this.readyState = 0;
    this.sent = [];
    this.onopen = null;
    this.onmessage = null;
    this.onerror = null;
    this.onclose = null;
    FakeSocket.instances.push(this);
  }
  send(data) { this.sent.push(JSON.parse(data)); }
  close() {
    this.readyState = 3;
    this.onclose?.();
  }
}

test('DeviceController sends a proper hello handshake and resolves on welcome', async () => {
  const previous = globalThis.WebSocket;
  globalThis.WebSocket = FakeSocket;
  try {
    const controller = new DeviceController({ controlUrl: 'ws://127.0.0.1:8765', controlToken: 'secret' });
    const pending = controller.connect();
    const socket = FakeSocket.instances.at(-1);
    socket.readyState = FakeSocket.OPEN;
    socket.onopen();
    assert.deepEqual(socket.sent[0], { type: 'hello', token: 'secret', client: 'web', version: 2 });
    const device = { host: 'test-host', screen: { width: 1920, height: 1080 } };
    socket.onmessage({ data: JSON.stringify({ type: 'welcome', device }) });
    assert.deepEqual(await pending, device);
    assert.equal(controller.connected, true);
    assert.equal(controller.state, 'connected');
  } finally {
    globalThis.WebSocket = previous;
  }
});

test('DeviceController rejects invalid tokens immediately', async () => {
  const previous = globalThis.WebSocket;
  globalThis.WebSocket = FakeSocket;
  try {
    const controller = new DeviceController({ controlUrl: 'ws://127.0.0.1:8765', controlToken: 'wrong' });
    const pending = controller.connect();
    const socket = FakeSocket.instances.at(-1);
    socket.onmessage({ data: JSON.stringify({ type: 'error', message: 'invalid token' }) });
    await assert.rejects(pending, /Invalid pairing token/);
    assert.equal(controller.state, 'error');
  } finally {
    globalThis.WebSocket = previous;
  }
});

class FakeNativeWebview {
  constructor() {
    this.listeners = new Set();
    this.sent = [];
  }
  addEventListener(type, callback) {
    if (type === 'message') this.listeners.add(callback);
  }
  removeEventListener(type, callback) {
    if (type === 'message') this.listeners.delete(callback);
  }
  postMessage(message) {
    this.sent.push(message);
  }
  receive(data) {
    for (const listener of this.listeners) listener({ data });
  }
}

test('DeviceController uses the built-in Windows transport without WebSocket or token', async () => {
  const previousWindow = globalThis.window;
  const previousWebSocket = globalThis.WebSocket;
  const webview = new FakeNativeWebview();
  globalThis.window = { __camboardDesktop: true, chrome: { webview } };
  globalThis.WebSocket = class {
    constructor() { throw new Error('WebSocket should not be used in the Windows app'); }
  };
  try {
    const controller = new DeviceController();
    assert.equal(controller.nativeAvailable, true);
    const pending = controller.connect();
    assert.deepEqual(webview.sent[0], { type: 'hello', client: 'windows-desktop', version: 2 });
    const device = { host: 'desktop', backend: 'native-windows', screen: { width: 1920, height: 1080 } };
    webview.receive({ type: 'welcome', device });
    assert.deepEqual(await pending, device);
    assert.equal(controller.connected, true);

    const click = controller.click('right');
    assert.deepEqual(webview.sent[1], { type: 'cmd', id: 1, action: 'pointer.click', args: { button: 'right' } });
    webview.receive({ type: 'ack', id: 1, result: true });
    assert.equal(await click, true);

    const typing = controller.type('hello');
    assert.deepEqual(webview.sent[2], { type: 'cmd', id: 2, action: 'key.type', args: { text: 'hello' } });
    webview.receive({ type: 'error', id: 2, message: 'clipboard busy' });
    await assert.rejects(typing, /clipboard busy/);

    controller.disconnect();
    assert.equal(controller.connected, false);
    assert.equal(controller.state, 'idle');
    assert.equal(webview.listeners.size, 0);
  } finally {
    globalThis.window = previousWindow;
    globalThis.WebSocket = previousWebSocket;
  }
});

test('DeviceController falls back to WebSocket when the desktop bridge is unavailable', () => {
  const previousWindow = globalThis.window;
  globalThis.window = { __camboardDesktop: true };
  try {
    const controller = new DeviceController({ controlUrl: 'ws://127.0.0.1:8765', controlToken: 'secret' });
    assert.equal(controller.nativeAvailable, false);
    assert.equal(controller.url, 'ws://127.0.0.1:8765');
  } finally {
    globalThis.window = previousWindow;
  }
});
