export const KINDS = [
  {
    k: 'Fashion',
    d: 'M8 3l4 3 4-3 4 3-3 4h-2v11H9V10H7L4 6z',
    w: ['fashion', 'cloth', 'dress', 'wear', 'fabric', 'ankara', 'shirt', 'gown', 'jean', 'thrift'],
  },
  {
    k: 'Beauty',
    d: 'M8 9h8v12H8zM10 9V5h4v4',
    w: ['beauty', 'perfume', 'cream', 'skin', 'makeup', 'lash', 'nail', 'body', 'soap', 'scent'],
  },
  {
    k: 'Hair & wigs',
    d: 'M6 20v-9a6 6 0 0 1 12 0v9M10 20v-8M14 20v-8',
    w: ['hair', 'wig', 'braid', 'bundle', 'frontal'],
  },
  {
    k: 'Food',
    d: 'M4 11h16a8 8 0 0 1-16 0zM9 7c0-2 2-2 2-4M13 7c0-2 2-2 2-4',
    w: ['food', 'cake', 'snack', 'drink', 'chops', 'pastr', 'juice', 'rice', 'spice', 'soup', 'meal', 'bake'],
  },
  {
    k: 'Gadgets',
    d: 'M7 3h10v18H7zM11 18h2',
    w: ['gadget', 'phone', 'laptop', 'charger', 'earpod', 'electronic', 'accessor'],
  },
  {
    k: 'Shoes & bags',
    d: 'M3 16h18v3H3zM3 16l2-6 5 2 4-4 4 3 3 5',
    w: ['shoe', 'bag', 'sneaker', 'slipper', 'sandal', 'purse', 'heel'],
  },
];
export const OTHER = { k: 'Other', d: 'M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z', w: [] };

const KEY = 'shopdesk-likes';
export function savedLikes() {
  try {
    return JSON.parse(localStorage.getItem(KEY) || '[]');
  } catch (e) {
    return [];
  }
}
export function saveLikes(l) {
  try {
    localStorage.setItem(KEY, JSON.stringify(l));
  } catch (e) {}
}
export function liked(text, likes) {
  const t = String(text || '').toLowerCase();
  return KINDS.some((x) => likes.includes(x.k) && x.w.some((w) => t.includes(w)));
}
