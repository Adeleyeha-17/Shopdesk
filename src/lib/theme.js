import { useEffect, useState } from 'react';

const KEY = 'shopdesk-theme';
export const THEMES = [
  ['light', 'Light'],
  ['dark', 'Dark'],
  ['system', 'Same as phone'],
];
const BAR = { light: '#ffffff', dark: '#0d0e10' };
const listeners = new Set();
const phoneDark =
  typeof window !== 'undefined' && window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null;

export function getTheme() {
  try {
    const t = localStorage.getItem(KEY);
    return t === 'dark' || t === 'system' ? t : 'light';
  } catch (e) {
    return 'light';
  }
}

export function shownTheme(t = getTheme()) {
  return t === 'system' ? (phoneDark && phoneDark.matches ? 'dark' : 'light') : t;
}

function apply() {
  const shown = shownTheme();
  document.documentElement.setAttribute('data-theme', shown);
  const bar = document.querySelector('meta[name="theme-color"]');
  if (bar) bar.setAttribute('content', BAR[shown]);
  listeners.forEach((fn) => fn());
}

export function setTheme(t) {
  try {
    localStorage.setItem(KEY, t);
  } catch (e) {}
  apply();
}

export function useTheme() {
  const [t, setT] = useState(getTheme);
  useEffect(() => {
    const fn = () => setT(getTheme());
    listeners.add(fn);
    return () => listeners.delete(fn);
  }, []);
  return t;
}

if (typeof document !== 'undefined') {
  apply();
  if (phoneDark && phoneDark.addEventListener)
    phoneDark.addEventListener('change', () => getTheme() === 'system' && apply());
  window.addEventListener('storage', (e) => e.key === KEY && apply());
}
