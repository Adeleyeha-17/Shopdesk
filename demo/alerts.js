import { demo } from './runtime.js';
import { supabase } from './database.js';

export { useLive, useUnread, channelName, buyerAlert } from '../src/lib/alerts.js';
export const useCount = () => {};

let state = 'off';
export const kick = () => {};
export const isInstalled = () => false;
export const alertsState = () => state;
export async function turnOnAlerts(ask = true) {
  if (!ask) return state === 'on';
  await new Promise((r) => setTimeout(r, 300));
  state = 'on';
  demo.setHint('On a real phone, ShopDesk asks to allow alerts. New orders and messages then show on the lock screen.');
  return true;
}
export const useInstall = () => [false, async () => false];
export async function signOut() {
  await supabase.auth.signOut();
}
