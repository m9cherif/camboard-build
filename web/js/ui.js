export const $ = (id) => document.getElementById(id);
export const $$ = (selector) => Array.from(document.querySelectorAll(selector));

export function el(tag, attrs = {}, children = []) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs)) {
    if (key === 'class') node.className = value;
    else if (key === 'text') node.textContent = value;
    else if (key.startsWith('on') && typeof value === 'function') node.addEventListener(key.slice(2), value);
    else if (value !== null && value !== undefined) node.setAttribute(key, value);
  }
  for (const child of [].concat(children)) {
    node.append(child instanceof Node ? child : document.createTextNode(String(child)));
  }
  return node;
}

let toastHost = null;

export function toast(message, type = 'info', ttl = 3400) {
  if (!toastHost) {
    toastHost = el('div', { class: 'toast-host', role: 'status', 'aria-live': 'polite' });
    document.body.appendChild(toastHost);
  }
  const node = el('div', { class: `toast toast-${type}` }, [
    el('span', { class: 'toast-dot' }),
    el('span', { text: message }),
  ]);
  toastHost.appendChild(node);
  requestAnimationFrame(() => node.classList.add('show'));
  setTimeout(() => {
    node.classList.remove('show');
    setTimeout(() => node.remove(), 300);
  }, ttl);
  return node;
}

export function setText(id, text) {
  const node = $(id);
  if (node) node.textContent = text;
}

export function setActive(group, active) {
  $$(group).forEach((node) => node.classList.toggle('active', node === active));
}

export function debounce(fn, ms = 150) {
  let timer;
  return (...args) => {
    clearTimeout(timer);
    timer = setTimeout(() => fn(...args), ms);
  };
}

export function throttle(fn, ms = 60) {
  let last = 0;
  let queued = null;
  return (...args) => {
    const now = Date.now();
    if (now - last >= ms) {
      last = now;
      fn(...args);
    } else if (!queued) {
      queued = setTimeout(() => {
        queued = null;
        last = Date.now();
        fn(...args);
      }, ms - (now - last));
    }
  };
}

export function formatDuration(ms) {
  const total = Math.floor(ms / 1000);
  const m = Math.floor(total / 60);
  const s = total % 60;
  return `${m}:${String(s).padStart(2, '0')}`;
}

export function openModal(id) {
  const node = $(id);
  if (!node) return;
  node.classList.add('open');
  node.setAttribute('aria-hidden', 'false');
  const focusable = node.querySelector('input, select, button, textarea');
  focusable?.focus();
}

export function closeModal(id) {
  const node = $(id);
  if (!node) return;
  node.classList.remove('open');
  node.setAttribute('aria-hidden', 'true');
}

export function wireModals() {
  $$('[data-close]').forEach((btn) => {
    btn.addEventListener('click', () => closeModal(btn.dataset.close));
  });
  $$('.modal').forEach((modal) => {
    modal.addEventListener('click', (event) => {
      if (event.target === modal) closeModal(modal.id);
    });
  });
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') $$('.modal.open').forEach((modal) => closeModal(modal.id));
  });
}

export function fitCanvas(canvas, width, height) {
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  canvas.width = Math.round(width * dpr);
  canvas.height = Math.round(height * dpr);
  const ctx = canvas.getContext('2d');
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  return ctx;
}

export function copyToClipboard(text) {
  return navigator.clipboard?.writeText(text).then(() => true).catch(() => false) ?? Promise.resolve(false);
}
