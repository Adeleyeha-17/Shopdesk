const KEY = (slug) => 'shopdesk-from:' + slug;
const WEEK = 7 * 864e5;
const TAGS = {
  wa: 'whatsapp',
  whatsapp: 'whatsapp',
  ig: 'instagram',
  instagram: 'instagram',
  tt: 'tiktok',
  tiktok: 'tiktok',
  fb: 'facebook',
  facebook: 'facebook',
  sc: 'snapchat',
  x: 'x',
  tw: 'x',
};

function fromThisVisit() {
  try {
    const tag = new URLSearchParams(window.location.search).get('s');
    if (tag && TAGS[tag.toLowerCase()]) return TAGS[tag.toLowerCase()];
  } catch (e) {}
  const ua = (navigator.userAgent || '').toLowerCase();
  if (ua.includes('instagram')) return 'instagram';
  if (ua.includes('musical_ly') || ua.includes('bytedancewebview') || ua.includes('tiktok')) return 'tiktok';
  if (ua.includes('fban') || ua.includes('fbav') || ua.includes('fb_iab')) return 'facebook';
  if (ua.includes('snapchat')) return 'snapchat';
  if (ua.includes('twitter')) return 'x';
  const ref = (document.referrer || '').toLowerCase();
  if (/instagram\./.test(ref)) return 'instagram';
  if (/tiktok\./.test(ref)) return 'tiktok';
  if (/facebook\.|fb\.com/.test(ref)) return 'facebook';
  if (/(^|\.)(t\.co|x\.com|twitter\.com)/.test(ref)) return 'x';
  return null;
}

export function noteSource(slug) {
  const s = fromThisVisit();
  if (!s) return;
  try {
    localStorage.setItem(KEY(slug), JSON.stringify({ s, at: Date.now() }));
  } catch (e) {}
}

export function sourceFor(slug) {
  try {
    const x = JSON.parse(localStorage.getItem(KEY(slug)) || 'null');
    if (x && x.s && Date.now() - x.at < WEEK) return x.s;
  } catch (e) {}
  return fromThisVisit() || 'direct';
}

export function visitorId() {
  try {
    let v = localStorage.getItem('shopdesk-visitor');
    if (!v) {
      v = (
        crypto.randomUUID ? crypto.randomUUID() : Math.random().toString(36).slice(2) + Date.now().toString(36)
      ).slice(0, 40);
      localStorage.setItem('shopdesk-visitor', v);
    }
    return v;
  } catch (e) {
    return 'nostore-' + Math.random().toString(36).slice(2, 14);
  }
}
