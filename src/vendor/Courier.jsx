// ShopDesk Delivery on a shop's order (only when Admin has switched it on; then every delivery order goes with it and is
// paid online):
//   new order  -> Get courier prices, pick one; the order is confirmed and the customer pays online (the price is added
//                 to their total, or comes out of the payment when the shop covers delivery)
//   paid       -> once every item is packed, book the courier (ShopDesk pays them)
//   on its way -> the courier, the rider, where it is, and the courier's tracking page
import React, { useEffect, useState } from 'react';
import { supabase } from '../lib/database.js';
import { money } from '../lib/moneyApi.js';
import { naira } from '../lib/money.js';
import { useShipment, ShipmentView } from '../shared/Shipment.jsx';

const FRESH = 6 * 864e5;
const STUCK = 864e5; // a day after booking with no pickup
const saved = (o) => {
  const q = o.delivery_quotes;
  return q && Array.isArray(q.list) && q.list.length && Date.now() - new Date(q.at).getTime() < FRESH ? q.list : null;
};
const hasPickup = (shop) => (shop.pickup_address || '').trim().length >= 5;

export function CourierPrices({ o, shop, code, run, say, goShop }) {
  const [list, setList] = useState(() => saved(o));
  const [pick, setPick] = useState(null);
  const [busy, setBusy] = useState(false);
  const covers = o.delivery_paid_by !== 'customer'; // the shop covers delivery: the price comes out of the payment
  if (!hasPickup(shop))
    return (
      <div className="courier">
        <span className="label">ShopDesk Delivery</span>
        <div className="btns">
          <button className="btn small ghost" onClick={goShop}>
            Add pickup address
          </button>
        </div>
      </div>
    );
  async function get() {
    setBusy(true);
    try {
      const r = await money('quote', { order: o.id });
      setList(r.list);
      setPick(null);
    } catch (e) {
      say(e.message);
    }
    setBusy(false);
  }
  async function use() {
    setBusy(true);
    await run(
      () => money('pick', { order: o.id, courier_id: pick.courier_id, service_code: pick.service_code }),
      null,
      `${code} confirmed with ${pick.name}. The customer can pay online now.`,
    );
    setBusy(false);
  }
  return (
    <div className="courier">
      <span className="label">ShopDesk Delivery</span>
      {!list ? (
        <>
          <span className="sub">
            {covers
              ? `You cover delivery: the price comes out of this order's ${naira(o.items_total)}.`
              : `The customer pays delivery with their order. You still get your full ${naira(o.items_total)}.`}
          </span>
          <div className="btns">
            <button className={'btn small' + (busy ? ' busy' : '')} onClick={get} disabled={busy}>
              {busy ? 'Getting prices…' : 'Get courier prices'}
            </button>
          </div>
        </>
      ) : (
        <>
          <div className="choices" role="radiogroup" aria-label={'Couriers for order ' + o.id}>
            {list.map((q) => {
              const on = !!pick && pick.courier_id === q.courier_id && pick.service_code === q.service_code;
              return (
                <button
                  key={q.courier_id + q.service_code}
                  className="choice courier-choice"
                  role="radio"
                  aria-checked={on}
                  onClick={() => setPick(q)}
                >
                  <strong>
                    {q.name}
                    {q.cheapest && <em className="tag">Cheapest</em>}
                    {q.fastest && !q.cheapest && <em className="tag">Fastest</em>}
                  </strong>
                  <span>{q.eta_text || 'Delivery time on booking'}</span>
                  <b className="num">{naira(q.price)}</b>
                  <i aria-hidden="true" />
                </button>
              );
            })}
          </div>
          <div className="btns">
            <button className="btn small" onClick={use} disabled={!pick || busy}>
              {pick ? `Confirm with ${pick.name} · ${naira(pick.price)}` : 'Pick a courier'}
            </button>
            <button className="linkbtn" onClick={get} disabled={busy}>
              {busy ? 'Getting prices…' : 'New prices'}
            </button>
          </div>
        </>
      )}
    </div>
  );
}

// A paid, packed order: see the couriers that can collect it now (price and time), pick one, book it. Nothing is charged
// until Book. The customer's delivery price stays what they paid.
export function CourierBook({ o, code, run, say, allPacked }) {
  const [list, setList] = useState(null);
  const [pick, setPick] = useState(null);
  const [busy, setBusy] = useState(false);
  async function see() {
    setBusy(true);
    try {
      const r = await money('options', { order: o.id });
      setList(r.list);
      setPick(r.list[0] || null);
    } catch (e) {
      if (say) say(e.message);
    }
    setBusy(false);
  }
  async function book() {
    setBusy(true);
    await run(
      () => money('book', { order: o.id, courier_id: pick.courier_id, service_code: pick.service_code }),
      null,
      `${pick.name} is coming to pick up ${code}.`,
    );
    setBusy(false);
  }
  return (
    <div className="slip">
      <span className="label">Delivery is already paid</span>
      {!list ? (
        <>
          <span className="sub">
            {allPacked ? 'See which couriers can collect it now, then book one.' : 'Tick every item as packed first.'}
          </span>
          <div className="btns">
            <button className={'btn small' + (busy ? ' busy' : '')} onClick={see} disabled={!allPacked || busy}>
              {busy ? 'Getting couriers…' : 'See couriers'}
            </button>
          </div>
        </>
      ) : (
        <>
          <div className="choices" role="radiogroup" aria-label={'Couriers for order ' + o.id}>
            {list.map((q) => {
              const on = !!pick && pick.courier_id === q.courier_id && pick.service_code === q.service_code;
              return (
                <button
                  key={q.courier_id + q.service_code}
                  className="choice courier-choice"
                  role="radio"
                  aria-checked={on}
                  onClick={() => setPick(q)}
                >
                  <strong>
                    {q.name}
                    {q.cheapest && <em className="tag">Cheapest</em>}
                    {q.fastest && !q.cheapest && <em className="tag">Fastest</em>}
                  </strong>
                  <span>{q.eta_text || 'Delivery time on booking'}</span>
                  <b className="num">{naira(q.price)}</b>
                  <i aria-hidden="true" />
                </button>
              );
            })}
          </div>
          <div className="btns">
            <button className={'btn small' + (busy ? ' busy' : '')} onClick={book} disabled={!pick || busy}>
              {busy ? 'Booking…' : pick ? `Book ${pick.name}` : 'Pick a courier'}
            </button>
            <button className="linkbtn" onClick={see} disabled={busy}>
              New prices
            </button>
          </div>
        </>
      )}
    </div>
  );
}

export function CourierTrack({ o, code, run }) {
  const [sh, setSh, refresh] = useShipment({ order: o.id });
  const [booked, setBooked] = useState(null); // when it was booked
  const [busy, setBusy] = useState(false);
  // the courier's news, now and every minute while it's on its way
  useEffect(() => {
    if (o.status !== 'out') return undefined;
    refresh();
    const t = setInterval(refresh, 60000);
    return () => clearInterval(t);
  }, [o.status, refresh]);
  useEffect(() => {
    let on = true;
    supabase
      .from('shipments')
      .select('courier, status, tracking_url, tracking_code, steps, rider, created_at')
      .eq('order_id', o.id)
      .maybeSingle()
      .then(({ data }) => {
        if (!on || !data) return;
        setSh(data);
        setBooked(data.created_at);
      });
    return () => {
      on = false;
    };
  }, [o.id, o.status, setSh]);
  // not picked up a day after booking: cancel it with that courier and book the cheapest other one
  const waiting = sh && ['pending', 'confirmed', 'rider_assigned'].includes(sh.status);
  const stuck = o.status === 'out' && waiting && booked && Date.now() - new Date(booked).getTime() > STUCK;
  async function change() {
    if (!run) return;
    setBusy(true);
    await run(
      () => money('recourier', { order: o.id }),
      null,
      (r) => `${code || 'The order'} is booked with ${(r && r.courier) || 'another courier'}.`,
    );
    setBusy(false);
  }
  return (
    <>
      <ShipmentView sh={sh} />
      {stuck && (
        <div className="slip">
          <span className="label">Not picked up yet</span>
          <span className="sub">
            {sh.courier} was booked over a day ago and hasn't collected it. Change to another courier: the customer's price
            stays the same.
          </span>
          <div className="btns">
            <button className={'btn small' + (busy ? ' busy' : '')} onClick={change} disabled={busy}>
              {busy ? 'Changing…' : 'Change courier'}
            </button>
          </div>
        </div>
      )}
    </>
  );
}
