import { useCallback, useEffect, useRef, useState } from 'react';
import { supabase } from './database.js';

let kickTimer = null;
export function kick() {
  if (!supabase || !supabase.functions) return;
  clearTimeout(kickTimer);
  kickTimer = setTimeout(() => {
    supabase.functions.invoke('push', { body: { action: 'flush' } }).catch(() => {});
  }, 250);
}

const isIos = () =>
  /iphone|ipad|ipod/i.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
export const isInstalled = () =>
  (window.matchMedia && window.matchMedia('(display-mode: standalone)').matches) ||
  window.navigator.standalone === true;
const canPush = () => 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;

export function alertsState() {
  if (!canPush()) return isIos() && !isInstalled() ? 'install' : 'none';
  if (Notification.permission === 'denied') return 'blocked';
  if (Notification.permission === 'granted') return 'on';
  return 'off';
}

function keyBytes(b64) {
  const s = b64.replace(/-/g, '+').replace(/_/g, '/');
  const bin = atob(s + '='.repeat((4 - (s.length % 4)) % 4));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}
const sameKey = (sub, key) => {
  const a = sub.options && sub.options.applicationServerKey && new Uint8Array(sub.options.applicationServerKey);
  const b = keyBytes(key);
  return !!a && a.length === b.length && a.every((x, i) => x === b[i]);
};

let publicKey = null;
async function serverKey() {
  if (publicKey) return publicKey;
  const { data, error } = await supabase.functions.invoke('push', { body: { action: 'key' } });
  if (error || !data || !data.key) throw new Error("Alerts aren't available right now. Try again later.");
  publicKey = data.key;
  return publicKey;
}

export async function turnOnAlerts(ask = true) {
  if (!canPush()) return false;
  let perm = Notification.permission;
  if (perm === 'default' && ask) perm = await Notification.requestPermission();
  if (perm !== 'granted') return false;
  const reg = await navigator.serviceWorker.ready;
  const key = await serverKey();
  let sub = await reg.pushManager.getSubscription();
  if (sub && !sameKey(sub, key)) {
    await sub.unsubscribe().catch(() => {});
    sub = null;
  }
  if (!sub) sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: keyBytes(key) });
  const j = sub.toJSON();
  const { error } = await supabase.rpc('save_push_sub', {
    p_endpoint: j.endpoint,
    p_p256dh: j.keys.p256dh,
    p_auth: j.keys.auth,
  });
  if (error) throw error;
  return true;
}

export async function signOut() {
  try {
    if (canPush() && navigator.serviceWorker.controller) {
      const reg = await navigator.serviceWorker.ready;
      const sub = await reg.pushManager.getSubscription();
      if (sub) await supabase.rpc('delete_push_sub', { p_endpoint: sub.endpoint });
    }
  } catch (e) {}
  await supabase.auth.signOut({ scope: 'local' });
}

let installEvent = null;
const installWatchers = new Set();
if (typeof window !== 'undefined') {
  window.addEventListener('beforeinstallprompt', (e) => {
    e.preventDefault();
    installEvent = e;
    installWatchers.forEach((f) => f(true));
  });
  window.addEventListener('appinstalled', () => {
    installEvent = null;
    installWatchers.forEach((f) => f(false));
  });
}
export function useInstall() {
  const [can, setCan] = useState(!!installEvent);
  useEffect(() => {
    installWatchers.add(setCan);
    return () => installWatchers.delete(setCan);
  }, []);
  const install = useCallback(async () => {
    if (!installEvent) return false;
    installEvent.prompt();
    const r = await installEvent.userChoice.catch(() => null);
    installEvent = null;
    setCan(false);
    return !!r && r.outcome === 'accepted';
  }, []);
  return [can, install];
}

let seq = 0;
export const channelName = (base) => base + '-' + ++seq + '-' + Math.random().toString(36).slice(2, 7);

let lastSeen = 0;
function seenNow() {
  if (document.visibilityState !== 'visible' || Date.now() - lastSeen < 60000) return;
  lastSeen = Date.now();
  supabase.rpc('seen_app').then(
    () => {},
    () => {},
  );
}

export function useLive(userId, run) {
  const ref = useRef(run);
  ref.current = run;
  useEffect(() => {
    if (!userId || !supabase) return undefined;
    const ch = supabase
      .channel(channelName('alerts-' + userId))
      .on(
        'postgres_changes',
        { event: 'INSERT', schema: 'public', table: 'notifications', filter: 'user_id=eq.' + userId },
        (p) => ref.current(p.new),
      )
      .subscribe();
    const back = () => {
      if (document.visibilityState !== 'visible') return;
      seenNow();
      ref.current(null);
    };
    seenNow();
    const beat = setInterval(seenNow, 4 * 60000);
    const fromWorker = (e) => e.data && e.data.type === 'shopdesk-alert' && ref.current(e.data.alert);
    document.addEventListener('visibilitychange', back);
    window.addEventListener('focus', back);
    window.addEventListener('online', back);
    if (navigator.serviceWorker) navigator.serviceWorker.addEventListener('message', fromWorker);
    return () => {
      clearInterval(beat);
      supabase.removeChannel(ch);
      document.removeEventListener('visibilitychange', back);
      window.removeEventListener('focus', back);
      window.removeEventListener('online', back);
      if (navigator.serviceWorker) navigator.serviceWorker.removeEventListener('message', fromWorker);
    };
  }, [userId]);
}

const BUYER_KINDS = ['shop_message', 'shop_news', 'cart_reminder'];
export const buyerAlert = (n) => !!n && (/^\/o\//.test(n.url || '') || BUYER_KINDS.includes(n.kind));

export function useUnread(userId, side) {
  const [all, setAll] = useState([]);
  const [loaded, setLoaded] = useState(false);
  const reload = useCallback(async () => {
    if (!userId) return;
    const { data } = await supabase
      .from('notifications')
      .select('id, order_id, kind, url')
      .is('read_at', null)
      .order('id', { ascending: false })
      .limit(300);
    setAll(data || []);
    setLoaded(true);
  }, [userId]);
  const mine = (n) => !side || (side === 'buyer') === buyerAlert(n);
  const list = all.filter(mine);
  const others = all.length - list.length;
  useEffect(() => {
    reload();
  }, [reload]);
  const markRead = useCallback(async (order, kind) => {
    setAll((l) => l.filter((n) => !((order == null || n.order_id === order) && (kind == null || n.kind === kind))));
    await supabase.rpc('mark_read', { p_order: order ?? null, p_kind: kind ?? null });
  }, []);
  const byOrder = {},
    chats = {};
  list.forEach((n) => {
    if (!n.order_id) return;
    byOrder[n.order_id] = (byOrder[n.order_id] || 0) + 1;
    if (n.kind === 'message') chats[n.order_id] = (chats[n.order_id] || 0) + 1;
  });
  return { list, loaded, byOrder, chats, others, reload, markRead };
}

export function useCount(count, base = 'ShopDesk') {
  useEffect(() => {
    const n = count > 9 ? '9+' : String(count);
    document.title = count > 0 ? `(${n}) ${base}` : base;
    try {
      if (count > 0 && navigator.setAppBadge) navigator.setAppBadge(count).catch(() => {});
      else if (navigator.clearAppBadge) navigator.clearAppBadge().catch(() => {});
    } catch (e) {}
  }, [count, base]);
}
