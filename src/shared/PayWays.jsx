// How the customer pays: by bank transfer or card, or directly to the shop's account. Customers never pick a
// payment company: ShopDesk starts the payment with the first one Admin has on (Paystack, Monnify, Flutterwave) and moves
// to the next if one is down. No fee lines anywhere: the pay button shows the one total.
import React from 'react';

// the payment companies, for Admin
export const WAYS = {
  paystack: { name: 'Paystack', what: 'Card, transfer, USSD or Pocket' },
  monnify: { name: 'Monnify', what: 'Card or bank transfer' },
  flutterwave: { name: 'Flutterwave', what: 'Card or bank transfer' },
};

export const HOW = {
  bank: { name: 'Bank transfer', what: 'Pay into a one-time account · confirmed automatically' },
  card: { name: 'Card', what: 'Visa, Mastercard or Verve' },
  shop: { name: 'Direct to shop', what: 'Transfer to the shop’s account · the shop confirms manually' },
};
export const howsFor = (onlineOnly) => (onlineOnly ? ['bank', 'card'] : ['bank', 'card', 'shop']);

// the way this phone paid last time, when it's on the list
const KEY = 'sd-pay-how';
export function lastHow(list) {
  try {
    const v = localStorage.getItem(KEY);
    if (list.includes(v)) return v;
  } catch {
    // private window: start from the first
  }
  return list[0];
}
export function keepHow(v) {
  try {
    localStorage.setItem(KEY, v);
  } catch {
    // nothing to keep it in
  }
}

// The card or transfer fee added on top so that what's left after the gateway's charges is base: whichever is higher,
// Paystack's (1.5% + ₦100, the ₦100 waived under ₦2,500, at most ₦2,000) or Flutterwave's (2% at most ₦2,000, plus 7.5% VAT,
// plus ₦50 stamp duty from ₦10,000), worked out again when the fee takes the total past ₦2,500 or ₦10,000. The same sums
// as the database's online_fee, in whole numbers so both round alike.
export function onlineFee(base) {
  if (!(base > 0)) return 0;
  let f = 0;
  for (let i = 0; i < 3; i++) {
    const p1 = Math.ceil((base * 1000) / 985);
    const paystack = base + f < 2500 && p1 < 2500 ? p1 - base : Math.min(Math.ceil(((base + 100) * 1000) / 985) - base, 2000);
    const f1 = Math.ceil((base * 10000) / 9785);
    const f2 = Math.ceil(((base + 50) * 10000) / 9785);
    const flutterwave = base + f < 10000 && f1 < 10000 ? f1 - base : f2 <= 100000 ? f2 - base : 2200;
    f = Math.max(paystack, flutterwave);
  }
  return f;
}

// What a customer paying online pays in all (the same sums as the database's order_money): ShopDesk's fee, plus the
// card fee when the customer pays it. p: checkout_pay.
export function onlineTotal(due, p) {
  if (!p || due <= 0) return due;
  const base = due + (p.service || 0);
  return base + (p.fee_by !== 'customer' ? 0 : onlineFee(base));
}

// Back from the payment page: the payment reference it added to the address, and whether the customer stopped.
// Paystack adds reference (and trxref), Monnify paymentReference, Flutterwave tx_ref and status.
export function backFromPay(search) {
  const q = new URLSearchParams(search);
  const ref = q.get('reference') || q.get('trxref') || q.get('paymentReference') || q.get('tx_ref');
  return ref ? { ref, stopped: q.get('status') === 'cancelled' } : null;
}

// big: the checkout card, with a heading like the other checkout cards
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
