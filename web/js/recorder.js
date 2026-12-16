function pickMimeType() {
  const candidates = [
    'video/webm;codecs=vp9,opus',
    'video/webm;codecs=vp8,opus',
    'video/webm',
    'video/mp4',
  ];
  if (typeof MediaRecorder === 'undefined') return '';
  for (const type of candidates) {
    if (MediaRecorder.isTypeSupported(type)) return type;
  }
  return '';
}

export class Recorder extends EventTarget {
  constructor() {
    super();
    this.recorder = null;
    this.chunks = [];
    this.mimeType = pickMimeType();
    this.startedAt = 0;
    this.timer = null;
  }

  get supported() {
    return typeof MediaRecorder !== 'undefined';
  }

  get recording() {
    return this.recorder && this.recorder.state === 'recording';
  }

  get duration() {
    return this.recording ? Date.now() - this.startedAt : 0;
  }

  emit(name, detail) {
    this.dispatchEvent(new CustomEvent(name, { detail }));
  }

  start(stream, options = {}) {
    if (!this.supported) throw new Error('MediaRecorder unsupported');
    if (this.recording) return;
    this.recorder = new MediaRecorder(stream, {
      mimeType: this.mimeType || undefined,
      videoBitsPerSecond: options.bitrate || 6_000_000,
    });
    this.chunks = [];
    this.recorder.ondataavailable = (event) => {
      if (event.data && event.data.size) this.chunks.push(event.data);
    };
    this.recorder.onstop = () => {
      const blob = new Blob(this.chunks, { type: this.mimeType || 'video/webm' });
      this.emit('stop', { blob, url: URL.createObjectURL(blob), mimeType: this.mimeType });
    };
    this.recorder.start(1000);
    this.startedAt = Date.now();
    this.timer = setInterval(() => this.emit('tick', { duration: this.duration }), 500);
    this.emit('start', {});
  }

  stop() {
    if (this.recorder && this.recorder.state !== 'inactive') this.recorder.stop();
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }
}

export function canvasToStream(canvas, fps = 30) {
  if (canvas.captureStream) return canvas.captureStream(fps);
  return null;
}

export function snapshotFromCanvas(canvas) {
  return canvas.toDataURL('image/png');
}

export function downloadBlob(blobOrUrl, filename) {
  const url = typeof blobOrUrl === 'string' ? blobOrUrl : URL.createObjectURL(blobOrUrl);
  const link = document.createElement('a');
  link.href = url;
  link.download = filename;
  document.body.appendChild(link);
  link.click();
  link.remove();
  if (typeof blobOrUrl !== 'string') setTimeout(() => URL.revokeObjectURL(url), 4000);
}

export function downloadText(text, filename, mime = 'application/json') {
  downloadBlob(new Blob([text], { type: mime }), filename);
}
