import { orderQuad, homographyFromQuads, applyHomography, invertHomography, pointInPolygon, quadQuality } from './geometry.js?v=0.4.17';
import { STORAGE, loadJSON, saveJSON } from './config.js?v=0.4.17';

export class Calibration {
  constructor(store = { corners: null, homography: null, source: null, savedAt: null, score: 0 }) {
    this.corners = store.corners || null;
    this.homography = store.homography || null;
    this.inverse = store.homography ? invertHomography(store.homography) : null;
    this.source = store.source || null;
    this.savedAt = store.savedAt || null;
    this.score = store.score || 0;
  }

  static load() {
    return new Calibration(loadJSON(STORAGE.calibration, { corners: null, homography: null }));
  }

  setFromCameraQuad(quad, source = 'manual', score = 0) {
    const ordered = orderQuad(quad);
    this.corners = ordered;
    this.homography = homographyFromQuads(ordered, [[0, 0], [1, 0], [1, 1], [0, 1]]);
    this.inverse = invertHomography(this.homography);
    this.source = source;
    this.score = score;
    this.savedAt = Date.now();
    this.save();
    return this;
  }

  setFromBoardQuad(quad, source = 'manual', score = 0) {
    const ordered = orderQuad(quad);
    this.homography = homographyFromQuads([[0, 0], [1, 0], [1, 1], [0, 1]], ordered);
    this.inverse = invertHomography(this.homography);
    this.corners = null;
    this.source = source;
    this.score = score;
    this.savedAt = Date.now();
    this.save();
    return this;
  }

  validate() {
    if (!this.homography) return { ok: false, reason: 'no homography' };
    const corners = [[0, 0], [1, 0], [1, 1], [0, 1]].map(([x, y]) => applyHomography(this.homography, x, y));
    if (!this.corners) this.corners = orderQuad(corners);
    const quality = quadQuality(this.corners);
    const sane = quality.score > 0.5;
    return { ok: sane, reason: sane ? 'ok' : 'degenerate quad', quality };
  }

  project(point) {
    if (!this.homography) return { x: point.x, y: point.y, calibrated: false };
    const [x, y] = applyHomography(this.homography, point.x, point.y);
    return { x, y, calibrated: true };
  }

  unproject(point) {
    if (!this.inverse) return { x: point.x, y: point.y, calibrated: false };
    const [x, y] = applyHomography(this.inverse, point.x, point.y);
    return { x, y, calibrated: true };
  }

  isInsideBoard(point, margin = 0) {
    if (!this.corners) return true;
    const m = margin;
    const poly = this.corners;
    if (m === 0) return pointInPolygon(poly, point.x, point.y);
    const cx = poly.reduce((s, p) => s + p[0], 0) / 4;
    const cy = poly.reduce((s, p) => s + p[1], 0) / 4;
    const shrunk = poly.map(([x, y]) => [x + (cx - x) * m, y + (cy - y) * m]);
    return pointInPolygon(shrunk, point.x, point.y);
  }

  save() {
    saveJSON(STORAGE.calibration, {
      corners: this.corners,
      homography: this.homography,
      source: this.source,
      savedAt: this.savedAt,
      score: this.score,
    });
  }

  clear() {
    this.corners = null;
    this.homography = null;
    this.inverse = null;
    this.source = null;
    this.savedAt = null;
    this.score = 0;
    saveJSON(STORAGE.calibration, { corners: null, homography: null });
  }

  export() {
    return JSON.stringify({
      type: 'camboard.calibration',
      version: 2,
      corners: this.corners,
      homography: this.homography,
      source: this.source,
      savedAt: this.savedAt,
      score: this.score,
    }, null, 2);
  }

  import(text) {
    const data = typeof text === 'string' ? JSON.parse(text) : text;
    this.corners = data.corners || null;
    this.homography = data.homography || null;
    this.inverse = this.homography ? invertHomography(this.homography) : null;
    this.source = data.source || 'imported';
    this.savedAt = data.savedAt || Date.now();
    this.score = data.score || 0;
    this.save();
    return this.validate();
  }
}
