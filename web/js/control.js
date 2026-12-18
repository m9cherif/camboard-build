export const CONTROL_ACTIONS = [
  'pointer.move', 'pointer.click', 'pointer.down', 'pointer.up', 'pointer.scroll',
  'pointer.doubleclick', 'pointer.drag', 'key.tap', 'key.combo', 'key.type',
  'media.playpause', 'media.next', 'media.prev', 'media.stop', 'volume.set', 'volume.up',
  'volume.down', 'volume.mute', 'brightness.set', 'brightness.up', 'brightness.down',
  'screenshot', 'launch', 'lock', 'notify', 'clipboard.set', 'window.minimize',
  'window.maximize', 'window.focus', 'screen.info', 'ping',
];

export class DeviceController extends EventTarget {
  constructor(settings = {}) {
    super();
    this.url = settings.controlUrl || '';
    this.token = settings.controlToken || '';
    this.socket = null;
    this.state = 'idle';
    this.device = null;
    this.pending = new Map();
    this.queue = [];
    this.seq = 0;
    this.lastError = null;
    this.rtt = 0;
  }

  configure(url, token) {
    this.url = url || '';
    this.token = token || '';
  }

  get connected() {
    return this.socket && this.socket.readyState === WebSocket.OPEN;
  }

  get status() {
    return { state: this.state, device: this.device, rtt: this.rtt, error: this.lastError };
  }

  emit() {
    this.dispatchEvent(new CustomEvent('status', { detail: this.status }));
  }

  connect() {
    if (!this.url) {
      this.lastError = 'No bridge URL configured';
      this.emit();
      return Promise.reject(new Error(this.lastError));
    }
    if (this.connected) return Promise.resolve(this.device);
    this.state = 'connecting';
    this.emit();
    return new Promise((resolve, reject) => {
      let settled = false;
      const fail = (message) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        this.state = 'error';
        this.lastError = message;
        this.emit();
        try { this.socket?.close(); } catch { /* ignore */ }
        reject(new Error(message));
      };
      try {
        this.socket = new WebSocket(this.url);
      } catch (error) {
        this.state = 'error';
        this.lastError = error.message;
        this.emit();
        reject(error);
        return;
      }
      const timer = setTimeout(() => {
        fail('Connection timed out — check the bridge is running and the URL/port are reachable');
      }, 6000);
      this.socket.onopen = () => {
        this.socket.send(JSON.stringify({ type: 'hello', token: this.token, client: 'web', version: 2 }));
      };
      this.socket.onmessage = (event) => {
        let msg;
        try { msg = JSON.parse(event.data); } catch { return; }
        if (msg.type === 'welcome') {
          this.state = 'connected';
          this.device = msg.device || {};
          this.emit();
          if (!settled) {
            settled = true;
            clearTimeout(timer);
            this.flush();
            resolve(this.device);
          }
        } else if (msg.type === 'error' && !msg.id) {
          fail(msg.message === 'invalid token' ? 'Invalid pairing token — copy the token printed by the agent' : (msg.message || 'Bridge rejected the connection'));
        } else if (msg.type === 'ack' || msg.type === 'error') {
          if (msg.id && this.pending.has(msg.id)) {
            const { resolve: res, reject: rej, sentAt } = this.pending.get(msg.id);
            this.pending.delete(msg.id);
            if (msg.type === 'ack') {
              this.rtt = Date.now() - sentAt;
              res(msg.result);
            } else {
              rej(new Error(msg.message || 'Control command failed'));
            }
          }
          this.emit();
        }
      };
      this.socket.onclose = () => {
        this.socket = null;
        if (!settled) {
          fail('Bridge closed the connection — check the agent console for the pairing token and startup errors');
          return;
        }
        if (this.state !== 'error') this.state = 'idle';
        this.emit();
      };
      this.socket.onerror = () => {
        if (!settled) fail('Bridge connection failed — is the agent running and reachable?');
      };
    });
  }

  disconnect() {
    try { this.socket?.close(); } catch { /* ignore */ }
    this.socket = null;
    this.state = 'idle';
    this.emit();
  }

  flush() {
    const pending = [...this.queue];
    this.queue = [];
    for (const item of pending) this.dispatch(item.action, item.args);
  }

  send(action, args = {}, expectsAck = false) {
    if (!this.connected) {
      if (expectsAck) return Promise.reject(new Error('Not connected'));
      return false;
    }
    const id = ++this.seq;
    const payload = { type: 'cmd', id, action, args };
    this.socket.send(JSON.stringify(payload));
    if (!expectsAck) return true;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject, sentAt: Date.now() });
      setTimeout(() => {
        if (this.pending.has(id)) {
          this.pending.delete(id);
          reject(new Error('Command timed out'));
        }
      }, 5000);
    });
  }

  dispatch(action, args = {}, expectsAck = false) {
    if (!CONTROL_ACTIONS.includes(action)) {
      return expectsAck ? Promise.reject(new Error(`Unknown action ${action}`)) : false;
    }
    if (!this.connected) {
      if (expectsAck) return Promise.reject(new Error('Bridge offline'));
      this.queue.push({ action, args });
      if (this.queue.length > 60) this.queue.shift();
      return false;
    }
    return this.send(action, args, expectsAck);
  }

  move(x, y) { return this.dispatch('pointer.move', { x, y }); }
  click(button = 'left') { return this.dispatch('pointer.click', { button }, true); }
  doubleClick() { return this.dispatch('pointer.doubleclick', {}, true); }
  scroll(dy, dx = 0) { return this.dispatch('pointer.scroll', { dy, dx }, true); }
  keyTap(key) { return this.dispatch('key.tap', { key }); }
  keyCombo(keys) { return this.dispatch('key.combo', { keys }, true); }
  type(text) { return this.dispatch('key.type', { text }, true); }
  media(command) { return this.dispatch(`media.${command}`, {}, true); }
  volume(command, value) { return this.dispatch(command === 'set' ? 'volume.set' : `volume.${command}`, value === undefined ? {} : { value }, true); }
  brightness(command, value) { return this.dispatch(command === 'set' ? 'brightness.set' : `brightness.${command}`, value === undefined ? {} : { value }, true); }
  screenshot() { return this.dispatch('screenshot', {}, true); }
  launch(app) { return this.dispatch('launch', { app }, true); }
  lock() { return this.dispatch('lock', {}, true); }
  notify(title, body) { return this.dispatch('notify', { title, body }, true); }
  clipboard(text) { return this.dispatch('clipboard.set', { text }, true); }
  screenInfo() { return this.dispatch('screen.info', {}, true); }
  ping() { return this.dispatch('ping', {}, true); }
}

export class BrowserDevice {
  constructor() {
    this.wakeLock = null;
    this.cursor = null;
  }

  async goFullscreen(element) {
    const target = element || document.documentElement;
    if (target.requestFullscreen) await target.requestFullscreen();
    return true;
  }

  async exitFullscreen() {
    if (document.fullscreenElement) await document.exitFullscreen();
    return true;
  }

  async keepAwake() {
    try {
      if ('wakeLock' in navigator) {
        this.wakeLock = await navigator.wakeLock.request('screen');
        return true;
      }
    } catch { /* ignore */ }
    return false;
  }

  async releaseAwake() {
    try { await this.wakeLock?.release(); } catch { /* ignore */ }
    this.wakeLock = null;
  }

  async copy(text) {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {
      return false;
    }
  }

  notify(title, body) {
    try {
      if ('Notification' in window && Notification.permission === 'granted') {
        new Notification(title, { body });
        return true;
      }
    } catch { /* ignore */ }
    return false;
  }

  speech(text) {
    try {
      if ('speechSynthesis' in window) {
        const utter = new SpeechSynthesisUtterance(text);
        speechSynthesis.speak(utter);
        return true;
      }
    } catch { /* ignore */ }
    return false;
  }
}
