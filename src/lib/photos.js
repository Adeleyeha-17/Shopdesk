import { supabase } from './database.js';

export const photoUrl = (path) =>
  supabase && path ? supabase.storage.from('product-photos').getPublicUrl(path).data.publicUrl : '';

export function newId() {
  if (window.crypto && crypto.randomUUID) return crypto.randomUUID();
  const b = crypto.getRandomValues(new Uint8Array(16));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  const h = [...b].map((x) => x.toString(16).padStart(2, '0')).join('');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

export function shrinkPhoto(file, max = 1000) {
  return new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onerror = () => reject(new Error('That photo could not be read.'));
    r.onload = () => {
      const im = new Image();
      im.onerror = () => reject(new Error('That file is not a photo we can read.'));
      im.onload = () => {
        const k = Math.min(1, max / Math.max(im.width, im.height));
        const c = document.createElement('canvas');
        c.width = Math.round(im.width * k);
        c.height = Math.round(im.height * k);
        c.getContext('2d').drawImage(im, 0, 0, c.width, c.height);
        c.toBlob((b) => (b ? resolve(b) : reject(new Error('That photo could not be saved.'))), 'image/jpeg', 0.82);
      };
      im.src = r.result;
    };
    r.readAsDataURL(file);
  });
}

export async function uploadOrderPhoto(orderId, kind, file) {
  const blob = await shrinkPhoto(file);
  const path = `${orderId}/${kind}-${newId()}.jpg`;
  const { error } = await supabase.storage.from('order-photos').upload(path, blob, { contentType: 'image/jpeg' });
  if (error) throw error;
  return path;
}

export async function uploadShopPhoto(shopId, file) {
  const blob = await shrinkPhoto(file);
  const path = `shop-${shopId}/m-${newId()}.jpg`;
  const { error } = await supabase.storage.from('order-photos').upload(path, blob, { contentType: 'image/jpeg' });
  if (error) throw error;
  return path;
}

export const VIDEO_SECONDS = 20;
export const VIDEO_MAX = 50 * 1024 * 1024;
const TOO_LONG = `Videos can be up to ${VIDEO_SECONDS} seconds. Record a shorter one.`;
const VIDEO_TYPES = {
  'video/mp4': 'mp4',
  'video/quicktime': 'mov',
  'video/webm': 'webm',
  'video/3gpp': '3gp',
  'video/x-matroska': 'mkv',
};

export function videoSeconds(file) {
  return new Promise((resolve) => {
    const v = document.createElement('video');
    const url = URL.createObjectURL(file);
    let done = false;
    const end = (d) => {
      if (done) return;
      done = true;
      URL.revokeObjectURL(url);
      resolve(d);
    };
    v.preload = 'metadata';
    v.muted = true;
    v.onloadedmetadata = () => end(Number.isFinite(v.duration) ? v.duration : null);
    v.onerror = () => end(null);
    setTimeout(() => end(null), 8000);
    v.src = url;
  });
}

export async function uploadShopVideo(shopId, file) {
  if (file.size > VIDEO_MAX) throw new Error(TOO_LONG);
  const secs = await videoSeconds(file);
  if ((secs != null && secs > VIDEO_SECONDS + 0.9) || (secs == null && file.size > 20 * 1024 * 1024))
    throw new Error(TOO_LONG);
  const type = VIDEO_TYPES[file.type] ? file.type : 'video/mp4';
  const path = `shop-${shopId}/m-${newId()}.${VIDEO_TYPES[type]}`;
  const { error } = await supabase.storage.from('chat-videos').upload(path, file, { contentType: type });
  if (error) throw error;
  return path;
}

export async function videoLink(path) {
  const { data, error } = await supabase.storage.from('chat-videos').createSignedUrls([path], 3600);
  return error || !data || !data[0] ? null : data[0].signedUrl;
}

export async function orderPhotoLinks(paths) {
  const list = [...new Set((paths || []).filter(Boolean))];
  if (!list.length) return {};
  const { data, error } = await supabase.storage.from('order-photos').createSignedUrls(list, 3600);
  if (error || !data) return {};
  const out = {};
  data.forEach((d) => {
    if (d && d.signedUrl) out[d.path] = d.signedUrl;
  });
  return out;
}

export async function uploadVerifyPhoto(shopId, kind, blob) {
  const path = `${shopId}/${kind}-${newId()}.jpg`;
  const { error } = await supabase.storage.from('verify-photos').upload(path, blob, { contentType: 'image/jpeg' });
  if (error) throw error;
  return path;
}

export async function verifyPhotoLinks(paths) {
  const list = (paths || []).filter(Boolean);
  if (!list.length) return {};
  const { data } = await supabase.storage.from('verify-photos').createSignedUrls(list, 600);
  const out = {};
  (data || []).forEach((d) => {
    if (d && d.signedUrl) out[d.path] = d.signedUrl;
  });
  return out;
}

export const removeVerifyPhotos = (paths) =>
  paths && paths.length ? supabase.storage.from('verify-photos').remove(paths) : Promise.resolve();
