import { flushSync } from 'react-dom';

export const currentPath = () => window.location.pathname;

const calm = () => !!(window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches);
let seq = 0;

export function transition(change, dir = 'none', after) {
  const run = () => {
    flushSync(change);
    if (after) after();
  };
  if (dir === 'none' || !document.startViewTransition || calm() || document.visibilityState !== 'visible') {
    run();
    return;
  }
  const id = ++seq;
  const root = document.documentElement;
  root.dataset.move = dir;
  const done = () => {
    if (seq === id) delete root.dataset.move;
  };
  try {
    const t = document.startViewTransition(run);
    t.ready.catch(() => {});
    t.finished.then(done, done);
  } catch (e) {
    done();
    run();
  }
}

export function depth(path) {
  const p =
    String(path || '/')
      .split(/[?#]/)[0]
      .replace(/\/+$/, '') || '/';
  if (p === '/' || p === '/admin') return 0;
  if (p === '/shops') return 0.5;
  if (['/orders', '/carts', '/orders/carts', '/help', '/email-off'].includes(p) || /^\/[^/]+\/cart$/.test(p)) return 2;
  if (p === '/account') return 2.5;
  if (p.startsWith('/account/') || p === '/orders/history' || p === '/legal' || /^\/[^/]+\/checkout$/.test(p)) return 3;
  if (p.startsWith('/o/')) return 4;
  if (p === '/privacy' || p === '/terms' || p === '/prohibited') return 5;
  return 1;
}
export function direction(from, to) {
  return depth(to) < depth(from) ? 'back' : 'forward';
}

let slideNext = null;
export const cameInApp = () => !!(window.history.state && window.history.state.from);
export function backInApp() {
  slideNext = 'back';
  window.history.back();
}
export function takeSlide() {
  const s = slideNext;
  slideNext = null;
  return s;
}

const spots = new Map();
let shownKey = null;
export const newKey = () => Math.random().toString(36).slice(2, 10);
export function keepSpot() {
  if (shownKey) spots.set(shownKey, window.scrollY);
}
export function nowShowing(k) {
  shownKey = k || null;
}
export function spotOf(state) {
  return state && state.k && spots.has(state.k) ? spots.get(state.k) : null;
}
export function startHistory() {
  try {
    if ('scrollRestoration' in window.history) window.history.scrollRestoration = 'manual';
    const st = window.history.state;
    if (!st || !st.k) window.history.replaceState({ ...(st || {}), k: newKey() }, '');
    shownKey = window.history.state.k;
  } catch (e) {}
}
