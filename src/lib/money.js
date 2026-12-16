export const naira = (n) => '₦' + Math.round(Number(n) || 0).toLocaleString('en-NG');

export const toInt = (v) => {
  const n = parseInt(String(v ?? '').replace(/[^\d]/g, ''), 10);
  return Number.isNaN(n) ? null : n;
};

export const toPay = (o) => o.items_total + (o.delivery_paid_by === 'customer' ? o.delivery_fee || 0 : 0);

export const owes = (o) => (o.status === 'awaiting' || o.status === 'part' ? Math.max(0, toPay(o) - o.amount_paid) : 0);

export const needsFee = (o) => o.mode === 'delivery' && o.delivery_paid_by === 'customer' && o.delivery_fee == null;
