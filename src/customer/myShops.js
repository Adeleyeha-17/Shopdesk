const KEY = 'shopdesk-shops';
const HIDDEN = 'shopdesk-shops-hidden';
const MAX = 60;

function read(key, empty) {
  try {
    const v = JSON.parse(localStorage.getItem(key) || 'null');
    return Array.isArray(v) ? v : empty;
  } catch (e) {
    return empty;
  }
}
function write(key, v) {
  try {
    localStorage.setItem(key, JSON.stringify(v));
  } catch (e) {}
}
const changed = () => window.dispatchEvent(new Event('shopdesk-shops'));

export const myShops = () => read(KEY, []).filter((s) => s && s.slug);
export const hiddenShops = () => read(HIDDEN, []);
export const lastShop = () => myShops()[0] || null;

export function rememberShop(slug, name, more = {}) {
  if (!slug) return;
  const list = myShops();
  const old = list.find((s) => s.slug === slug) || {};
  write(
    KEY,
    [
      { ...old, ...more, slug, name: name || old.name || slug, at: Date.now() },
      ...list.filter((s) => s.slug !== slug),
    ].slice(0, MAX),
  );
  const hidden = hiddenShops();
  if (hidden.includes(slug))
    write(
      HIDDEN,
      hidden.filter((x) => x !== slug),
    );
  changed();
}

export function noteShop(slug, more) {
  const list = myShops();
  const i = list.findIndex((s) => s.slug === slug);
  if (i < 0) return;
  list[i] = { ...list[i], ...more };
  write(KEY, list);
}

export function forgetShop(slug) {
  write(
    KEY,
    myShops().filter((s) => s.slug !== slug),
  );
  const hidden = hiddenShops();
  if (!hidden.includes(slug)) write(HIDDEN, [...hidden, slug]);
  changed();
}
