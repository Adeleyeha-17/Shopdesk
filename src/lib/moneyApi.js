// Pay online and ShopDesk Delivery: whether each is switched on (asked once per page load), and the money server
// function that talks to Paystack and the courier service (supabase/functions/money).
// Both stay hidden until Admin switches them on, and also if the database hasn't been updated yet.
import { useEffect, useState } from 'react';
import { supabase } from './database.js';

const OFF = { online: false, delivery: false };
// shop: the link name of the shop being looked at; without it, the signed-in person's own shop (a test shop has
// ShopDesk Delivery even while it is off for everyone)
const switches = new Map();
export function moneySwitches(shop) {
  const key = shop || '';
  // the signed-in person's own answer too, so their shop pages have it at once (one small call, once per page load)
  if (shop) moneySwitches();
  if (!switches.has(key))
    switches.set(
      key,
      supabase.rpc('money_switches', shop ? { p_shop: shop } : {}).then(
        ({ data, error }) => (error || !data ? OFF : data),
        () => OFF,
      ),
    );
  return switches.get(key);
}
export function useMoneySwitches(shop) {
  const [s, setS] = useState(OFF);
  useEffect(() => {
    let on = true;
    moneySwitches(shop).then((x) => on && setS({ ...x, loaded: true }));
    return () => {
      on = false;
    };
  }, [shop]);
  return s;
}

// Calls the money function. Throws with a sentence the person can read.
export async function money(action, body = {}) {
  const { data, error } = await supabase.functions.invoke('money', { body: { action, ...body } });
  if (error || !data) throw new Error("Couldn't reach ShopDesk. Check your connection and try again.");
  if (data.error) throw new Error(data.error);
  return data;
}

// What the courier service says about a delivery, in plain words.
const STATUS = {
  pending: 'Booked · waiting for pickup',
  confirmed: 'Booked · waiting for pickup',
  rider_assigned: 'Rider coming to pick it up',
  picked_up: 'Picked up',
  in_transit: 'On the way',
  out_for_delivery: 'Out for delivery',
  completed: 'Delivered',
  delivered: 'Delivered',
  cancelled: 'Cancelled by the courier',
  returned: 'Returned to the shop',
};
export const shipStatus = (s) =>
  STATUS[s] || (s ? s.charAt(0).toUpperCase() + s.slice(1).replace(/_/g, ' ') : 'Booked');
