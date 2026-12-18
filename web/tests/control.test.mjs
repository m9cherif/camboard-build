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
