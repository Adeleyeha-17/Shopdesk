const listeners = new Set();
let path = '/';
let hint = '';

function safeHash(name) {
  try {
    window.history.replaceState(null, '', name ? '#' + name : window.location.pathname);
  } catch (e) {}
}

export const demo = {
  get path() {
    return path;
  },
  go(to) {
    const [p, h] = String(to || '/').split('#');
    path = p || '/';
    if (h !== undefined) safeHash(h);
    demo.changed();
  },
  setHash: safeHash,
  get hint() {
    return hint;
  },
  setHint(t) {
    hint = t || '';
    demo.changed();
  },
  subscribe(fn) {
    listeners.add(fn);
    return () => listeners.delete(fn);
  },
  changed() {
    listeners.forEach((fn) => fn());
  },
};

window.__demo = demo;
