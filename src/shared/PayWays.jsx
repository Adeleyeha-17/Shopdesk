import React from 'react';

export const WAYS = {
  flutterwave: { name: 'Flutterwave', what: 'Card or bank transfer' },
  paystack: { name: 'Paystack', what: 'Card, transfer or USSD' },
};

export const HOW = {
  bank: { name: 'Bank transfer', what: 'Pay into a one-time account · confirmed automatically' },
  card: { name: 'Card', what: 'Visa, Mastercard or Verve' },
  shop: { name: 'Direct to shop', what: 'Transfer to the shop’s account · the shop confirms manually' },
};
export const howsFor = (onlineOnly) => (onlineOnly ? ['bank', 'card'] : ['bank', 'card', 'shop']);

const KEY = 'sd-pay-how';
export function lastHow(list) {
  try {
    const v = localStorage.getItem(KEY);
    if (list.includes(v)) return v;
  } catch {}
  return list[0];
}
export function keepHow(v) {
  try {
    localStorage.setItem(KEY, v);
  } catch {}
}

export function onlineFee(base) {
  if (!(base > 0)) return 0;
  let f = 0;
  for (let i = 0; i < 3; i++) {
    const p1 = Math.ceil((base * 1000) / 985);
    const paystack =
      base + f < 2500 && p1 < 2500 ? p1 - base : Math.min(Math.ceil(((base + 100) * 1000) / 985) - base, 2000);
    const f1 = Math.ceil((base * 10000) / 9785);
    const f2 = Math.ceil(((base + 50) * 10000) / 9785);
    const flutterwave = base + f < 10000 && f1 < 10000 ? f1 - base : f2 <= 100000 ? f2 - base : 2200;
    f = Math.max(paystack, flutterwave);
  }
  return f;
}

export function onlineTotal(due, p) {
  if (!p || due <= 0) return due;
  const base = due + (p.service || 0);
  return base + (p.fee_by !== 'customer' ? 0 : onlineFee(base));
}

export function backFromPay(search) {
  const q = new URLSearchParams(search);
  const ref = q.get('tx_ref') || q.get('reference');
  return ref ? { ref, stopped: q.get('status') === 'cancelled' } : null;
}

export function PayWith({ list, value, onChange, disabled, big }) {
  return (
    <div className="pay-ways">
      {big ? (
        <h2 className="co-title" id="payWithTitle">
          How will you pay?
        </h2>
      ) : (
        <p className="pay-ways-title" id="payWithTitle">
          Pay with
        </p>
      )}
      <div className="choices" role="radiogroup" aria-labelledby="payWithTitle">
        {list.map((h) => (
          <button
            key={h}
            type="button"
            className="choice"
            role="radio"
            aria-checked={value === h}
            onClick={() => onChange(h)}
            disabled={disabled}
          >
            <strong>{HOW[h].name}</strong>
            <span>{HOW[h].what}</span>
            <i aria-hidden="true" />
          </button>
        ))}
      </div>
    </div>
  );
}
