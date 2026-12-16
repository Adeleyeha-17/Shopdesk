import { useEffect, useState } from 'react';
import { supabase } from './database.js';

const OFF = { online: false, delivery: false };
const switches = new Map();
export function moneySwitches(shop) {
  const key = shop || '';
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

async function call(action, body) {
  const { data, error } = await supabase.functions.invoke('money', { body: { action, ...body } });
  if (error || !data) throw new Error("Couldn't reach ShopDesk. Check your connection and try again.");
  return data;
}

export async function money(action, body = {}) {
  let data = await call(action, body);
  if (data.signin) {
    const { data: fresh } = await supabase.auth.refreshSession();
    if (fresh?.session) data = await call(action, body);
    if (data.signin) {
      await supabase.auth.signOut({ scope: 'local' });
      window.location.reload();
    }
  }
  if (data.error) throw new Error(data.error);
  return data;
}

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
