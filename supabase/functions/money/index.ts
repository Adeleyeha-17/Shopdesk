// @ts-nocheck
// ShopDesk money (a Supabase Edge Function named "money"): paying online (Paystack, Monnify, Flutterwave), and ShopDesk
// Delivery with Fez and Shipbubble.
// Both stay off until they are switched on in Admin > Payments & delivery.
//
// Paying online: the customer pays once. The goods money settles straight into the shop's own bank account (a Paystack
// subaccount made from the bank details the shop already gave), and when the order goes with ShopDesk Delivery, the delivery
// fee goes to ShopDesk's account in the same payment. ShopDesk never holds a shop's money. The card fee (enough for
// Paystack's or Flutterwave's, see online_fee) and ShopDesk's small fee are added on top for the customer (Admin can change
// who pays the card fee), so the shop gets the full amount. Leave Paystack's "pass fees to customers" off, and set
// Flutterwave's Transaction fees to "Charge me for this": the fee is already added here.
// ShopDesk Delivery: ShopDesk has the courier accounts (Fez, Shipbubble) and pays couriers from its wallets there. A shop
// gets prices from every courier whose keys are in and picks one; each courier collects from the shop's own address.
//
//   POST {"action":"quote", "order":id}                      shop: courier prices for a new order
//   POST {"action":"pick", "order":id, "courier_id", "service_code"}   shop: pick one; it becomes the delivery fee
//   POST {"action":"book", "order":id}                       shop: book the courier for a paid, packed order
//   POST {"action":"track", "order":id} or {"token":...}     shop or customer: the latest from the courier
//   POST {"action":"pay", "token":...}                       customer: start paying online, returns the Paystack page
//   POST {"action":"paylink", "pay":...}                   anyone with the order's pay link: pay it online for the customer
//   POST {"action":"check", "reference":...}                 customer back from Paystack: was it paid?
//   POST {"action":"bank", "account_number", "bank"?}        signed in: which bank the account is at, and the name on it (live key only)
//   POST {"action":"status"}                                 admin: are the keys set, test or live, courier wallet balance
//   POST ?hook=paystack                                      Paystack's webhook
//   POST ?hook=monnify, ?hook=flutterwave                    their webhooks (each payment is checked with the gateway first)
//   POST ?hook=shipbubble, ?hook=fez                         the couriers' webhooks (Fez's is checked with Fez first)
//
// Secrets (Edge Functions -> Secrets): PAYSTACK_SECRET_KEY, SHIPBUBBLE_API_KEY, and for Fez FEZ_SECRET_KEY (or, on Fez's
// test system, FEZ_USER_ID and FEZ_PASSWORD; FEZ_BASE_URL overrides Fez's address). Test keys while testing, live keys once the
// accounts are approved. While the Paystack key is a test key, only test shops (marked in Admin) can be paid online, and the
// account-name check on the shop form is off, so a test payment can never mark a real shop's order as paid. SUPABASE_URL, SUPABASE_ANON_KEY and SUPABASE_DB_URL are provided by Supabase.
// Deploy with "Verify JWT" turned off (the function checks who is asking itself, and the webhooks have no sign-in).
import postgres from 'npm:postgres@3.4.5';

const SITE = 'https://shopdesk.com.ng';
const PAYSTACK = 'https://api.paystack.co';
const MONNIFY_LIVE = 'https://api.monnify.com';
const MONNIFY_TEST = 'https://sandbox.monnify.com';
const FLUTTERWAVE = 'https://api.flutterwave.com/v3';
// The gateways customers can pay through. Each one sends the shop's share straight to the shop's own bank account.
export const GATEWAYS = ['paystack', 'monnify', 'flutterwave'];
const NAMES = { paystack: 'Paystack', monnify: 'Monnify', flutterwave: 'Flutterwave' };
const SHIPBUBBLE = 'https://api.shipbubble.com/v1';
const FEZ_TEST = 'https://apisandbox.fezdelivery.co/v1';
const FEZ_LIVE = 'https://api.fezdelivery.co/v1';
const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (o, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

// A message meant for the person (shown in the app as it is).
class Say extends Error {}
const say = (m) => new Say(m);

const enc = new TextEncoder();
async function hmac512(key, body) {
  const k = await crypto.subtle.importKey('raw', enc.encode(key), { name: 'HMAC', hash: 'SHA-512' }, false, ['sign']);
  return new Uint8Array(await crypto.subtle.sign('HMAC', k, enc.encode(body)));
}
const hex = (b) => Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('');
const b64 = (b) => btoa(String.fromCharCode(...b));
function same(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

// Today's date in Lagos, as yyyy-mm-dd.
const lagosDate = (now = Date.now()) => new Date(now + 3600000).toISOString().slice(0, 10);
const validDate = (s) => (s && !Number.isNaN(Date.parse(s)) ? new Date(s).toISOString() : null);
// Prices the customer sees end in 0 or 50.
const roundUp = (n) => Math.ceil(n / 50) * 50;

export function makeApi(env, fetcher) {
  const get = (k) => env(k) || '';

  async function call(base, path, key, body, method) {
    let r, j;
    try {
      r = await fetcher(base + path, {
        method: method || (body ? 'POST' : 'GET'),
        headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
        body: body ? JSON.stringify(body) : undefined,
      });
      j = await r.json().catch(() => ({}));
    } catch (e) {
      console.error(base + path + ': ' + e.message);
      throw say('The connection dropped. Try again.');
    }
    if (!r.ok || j.status === false || j.status === 'failed' || j.status === 'error') {
      const e = new Error(String(j.message || 'HTTP ' + r.status));
      e.http = r.status;
      e.body = j;
      throw e;
    }
    return j.data;
  }

  const paystack = (path, body, method) => {
    const key = get('PAYSTACK_SECRET_KEY');
    if (!key) throw say('Paying online isn’t set up yet. Pay by transfer for now.');
    return call(PAYSTACK, path, key, body, method);
  };
  // a test key (sk_test_…): only test shops can be paid online
  const testKey = () => !!get('PAYSTACK_SECRET_KEY') && !get('PAYSTACK_SECRET_KEY').startsWith('sk_live_');

  // Monnify: a short-lived token from the API key and secret key. MK_PROD_ keys are live, MK_TEST_ keys use the sandbox.
  let mnToken = '', mnUntil = 0;
  const mnBase = () => (get('MONNIFY_API_KEY').startsWith('MK_PROD_') ? MONNIFY_LIVE : MONNIFY_TEST);
  async function monnify(path, body, method) {
    const key = get('MONNIFY_API_KEY'), secret = get('MONNIFY_SECRET_KEY');
    if (!key || !secret || !get('MONNIFY_CONTRACT_CODE')) throw say('Paying with Monnify isn’t set up yet. Pick another way to pay.');
    let r, j;
    try {
      if (!mnToken || Date.now() > mnUntil) {
        r = await fetcher(mnBase() + '/api/v1/auth/login', { method: 'POST', headers: { Authorization: 'Basic ' + btoa(key + ':' + secret) } });
        j = await r.json().catch(() => ({}));
        if (!r.ok || !j.requestSuccessful) throw Object.assign(new Error('monnify login: ' + (j.responseMessage || r.status)), { http: r.status });
        mnToken = j.responseBody.accessToken;
        mnUntil = Date.now() + Math.max(60, Number(j.responseBody.expiresIn || 600) - 60) * 1000;
      }
      r = await fetcher(mnBase() + path, {
        method: method || (body ? 'POST' : 'GET'),
        headers: { Authorization: 'Bearer ' + mnToken, 'Content-Type': 'application/json' },
        body: body ? JSON.stringify(body) : undefined,
      });
      j = await r.json().catch(() => ({}));
    } catch (e) {
      if (e.http) throw e;
      console.error(path + ': ' + e.message);
      throw say('The connection dropped. Try again.');
    }
    if (r.status === 401) mnToken = '';
    if (!r.ok || j.requestSuccessful === false) throw Object.assign(new Error(String(j.responseMessage || 'HTTP ' + r.status)), { http: r.status, body: j });
    return j.responseBody;
  }
  // Flutterwave: FLWSECK_TEST-… keys are test keys
  const flutterwave = (path, body, method) => {
    const key = get('FLW_SECRET_KEY');
    if (!key) throw say('Paying with Flutterwave isn’t set up yet. Pick another way to pay.');
    return call(FLUTTERWAVE, path, key, body, method);
  };
  // 'live', 'test', or null when the gateway's keys aren't in
  const modeOf = (g) => {
    if (g === 'paystack') return get('PAYSTACK_SECRET_KEY') ? (testKey() ? 'test' : 'live') : null;
    if (g === 'monnify') return get('MONNIFY_API_KEY') ? (get('MONNIFY_API_KEY').startsWith('MK_PROD_') ? 'live' : 'test') : null;
    if (g === 'flutterwave') return get('FLW_SECRET_KEY') ? (/_TEST/i.test(get('FLW_SECRET_KEY')) ? 'test' : 'live') : null;
    return null;
  };
  const ship = (path, body, method) => {
    const key = get('SHIPBUBBLE_API_KEY');
    if (!key) throw say('ShopDesk Delivery isn’t set up yet. Use your own rider for now.');
    return call(SHIPBUBBLE, path, key, body, method);
  };

  // Fez: every call carries the organisation's secret key (FEZ_SECRET_KEY, from Developers > Manage API Key on the Fez
  // business portal) and, when FEZ_USER_ID and FEZ_PASSWORD are set, a sign-in token from them. With only the user ID and
  // password it is Fez's test system. FEZ_BASE_URL overrides the address.
  const fezBase = () => (get('FEZ_BASE_URL') || (get('FEZ_SECRET_KEY') ? FEZ_LIVE : FEZ_TEST)).replace(/\/+$/, '');
  let fzToken = '', fzSecret = '', fzUntil = 0;
  async function fez(path, body, method) {
    const user = get('FEZ_USER_ID'), password = get('FEZ_PASSWORD'), key = get('FEZ_SECRET_KEY');
    if (!key && (!user || !password)) throw say('ShopDesk Delivery isn’t set up yet. Use your own rider for now.');
    let r, j;
    try {
      // Fez wants both a sign-in token (user ID and password) and the organisation's secret key on every call
      if (!user || !password) fzSecret = key;
      else if (!fzToken || Date.now() > fzUntil) {
        r = await fetcher(fezBase() + '/user/authenticate', {
          method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ user_id: user, password }),
        });
        j = await r.json().catch(() => ({}));
        const t = j?.authDetails?.authToken;
        if (!r.ok || !t) throw Object.assign(new Error('fez sign-in: ' + (j.description || r.status)), { http: r.status });
        fzToken = t;
        fzSecret = j?.orgDetails?.['secret-key'] || j?.orgDetails?.secret_key || key || '';
        const until = Date.parse(j?.authDetails?.expireToken || '');
        fzUntil = Number.isNaN(until) ? Date.now() + 30 * 60000 : Math.min(until - 60000, Date.now() + 12 * 3600000);
      }
      r = await fetcher(fezBase() + path, {
        method: method || (body ? 'POST' : 'GET'),
        headers: { ...(fzToken ? { Authorization: 'Bearer ' + fzToken } : {}), 'secret-key': fzSecret, 'Content-Type': 'application/json' },
        body: body ? JSON.stringify(body) : undefined,
      });
      j = await r.json().catch(() => ({}));
    } catch (e) {
      if (e.http) throw e;
      console.error('fez ' + path + ': ' + e.message);
      throw say('The connection dropped. Try again.');
    }
    if (r.status === 401) fzToken = '';
    if (!r.ok || /^error$/i.test(String(j.status || ''))) throw Object.assign(new Error(String(j.description || j.message || 'HTTP ' + r.status)), { http: r.status, body: j });
    return j;
  }
  const fezMode = () => (get('FEZ_SECRET_KEY') || (get('FEZ_USER_ID') && get('FEZ_PASSWORD')) ? (fezBase().includes('sandbox') ? 'test' : 'live') : null);
  return { paystack, monnify, flutterwave, ship, fez, fezMode, get, testKey, modeOf, testMode: (g) => modeOf(g) === 'test' };
}

// ---------- ShopDesk Delivery ----------

// The courier service's goods categories, matched to what the shop sells.
let categories = null;
const CATEGORY_WORDS = [
  [/food|cake|snack|drink|grocer|kitchen|meal|chop|pastr|bak/i, /food/i],
  [/phone|laptop|gadget|electronic|computer|tech|charger|accessor.*phone/i, /electronic|gadget/i],
  [/jewel|gold|bead|ring|necklace|earring/i, /jewel/i],
  [/cloth|wear|fashion|shoe|sneaker|dress|shirt|gown|ankara|lace|fabric|thrift|wig|hair/i, /fashion|wear|cloth/i],
  [/bag|watch|accessor|belt|glass|cap|hat/i, /accessor/i],
  [/cream|skin|beauty|cosmetic|perfume|soap|makeup|body/i, /beauty|cosmetic|health/i],
  [/book|station/i, /book|document/i],
];
export async function categoryFor(api, sells) {
  if (!categories) categories = (await api.ship('/shipping/labels/categories')) || [];
  const find = (re) => categories.find((c) => re.test(c.category || ''));
  for (const [words, name] of CATEGORY_WORDS) if (words.test(sells || '')) {
    const c = find(name);
    if (c) return c.category_id;
  }
  const other = find(/other|general|miscell/i) || find(/fashion|wear/i) || categories[0];
  if (!other) throw say('ShopDesk Delivery can’t get prices right now. Try again shortly.');
  return other.category_id;
}

async function addressCode(api, who) {
  try {
    const d = await api.ship('/shipping/address/validate', who);
    if (!d?.address_code) throw new Error('no address code');
    return d.address_code;
  } catch (e) {
    if (e instanceof Say) throw e;
    console.error('address check: ' + e.message);
    return null;
  }
}

// Gets the pickup address code of the shop (checked once, kept until the shop changes its pickup address).
async function pickupCode(sql, api, shop) {
  if (shop.pickup_code) return shop.pickup_code;
  const code = await addressCode(api, {
    name: shop.name, email: shop.email, phone: shop.phone || '', address: shop.pickup_address,
  });
  if (!code) throw say('The courier service couldn’t find your pickup address. Check it on the Shop tab: add the street, area and city.');
  await sql`update public.shops set pickup_code = ${code} where id = ${shop.id} and pickup_address = ${shop.pickup_address}`;
  return code;
}

// Shipbubble's courier prices for an order. info is what money_quote_info returns.
async function shipbubbleQuotes(sql, api, info) {
  const { order, shop, items, margin } = info;
  const from = await pickupCode(sql, api, shop);
  const address = order.area && !order.address.toLowerCase().includes(String(order.area).toLowerCase()) ? order.address + ', ' + order.area : order.address;
  const to = await addressCode(api, {
    name: order.name, email: order.email || 'order' + order.id + '@shopdesk.com.ng', phone: order.phone, address,
    ...(order.lat != null && order.lng != null ? { latitude: Number(order.lat), longitude: Number(order.lng) } : {}),
  });
  if (!to) throw say('The courier service couldn’t find the delivery address. Ask the customer for the street, area and city, or use your own rider.');
  let d;
  try {
    d = await api.ship('/shipping/fetch_rates', {
      sender_address_code: from,
      reciever_address_code: to,
      pickup_date: lagosDate(),
      category_id: await categoryFor(api, shop.sells),
      package_items: (items || []).map((i) => ({
        name: String(i.name).slice(0, 80), description: String(i.name).slice(0, 120), unit_weight: '0.5', unit_amount: String(i.price), quantity: String(i.qty),
      })),
      package_dimension: { length: 30, width: 25, height: 15 },
      delivery_instructions: 'Order #' + order.id + ' from ' + shop.name + ' (ShopDesk)',
    });
  } catch (e) {
    if (e instanceof Say) throw e;
    console.error('fetch_rates: ' + e.message);
    throw say('No courier can take this order right now. Try again later or use your own rider.');
  }
  const list = (d?.couriers || [])
    .filter((c) => c.courier_id && c.service_code && Number(c.rate_card_amount || c.total) > 0 && doorToDoor(c))
    .map((c) => ({
      courier_id: String(c.courier_id),
      service_code: String(c.service_code),
      name: String(c.courier_name || 'Courier').slice(0, 60),
      image: c.courier_image || null,
      cost: Math.round(Number(c.total || c.rate_card_amount)),
      price: roundUp(Number(c.rate_card_amount || c.total) + Number(margin || 0)),
      eta: validDate(c.delivery_eta_time),
      eta_text: String(c.delivery_eta || '').slice(0, 60),
      token: d.request_token,
    }))
    .sort((a, b) => a.price - b.price)
    .slice(0, 6);
  if (!list.length) throw say('No courier can take this order right now. Try again later or use your own rider.');
  const fastest = d.fastest_courier;
  if (fastest) for (const q of list) q.fastest = q.courier_id === String(fastest.courier_id) && q.service_code === String(fastest.service_code);
  return list;
}

// The couriers ShopDesk Delivery can use now: keys in, and with test keys only for test shops.
function couriersFor(api, shop) {
  const out = [];
  if (api.fezMode() && (api.fezMode() === 'live' || shop.test)) out.push('fez');
  if (api.get('SHIPBUBBLE_API_KEY')) out.push('shipbubble');
  return out;
}

// Courier prices for an order from every courier that's on, cheapest first. A courier that can't take it is left out; when
// none can, the first reason is given. info is what money_quote_info returns.
export async function fetchQuotes(sql, api, info) {
  const couriers = couriersFor(api, info.shop);
  if (!couriers.length) throw say('ShopDesk Delivery isn’t set up yet. Use your own rider for now.');
  const got = await Promise.allSettled(couriers.map((c) => (c === 'fez' ? fezQuotes(api, info) : shipbubbleQuotes(sql, api, info))));
  let all = got.flatMap((g) => (g.status === 'fulfilled' ? g.value : []));
  // Shipbubble's couriers come first for now: Fez is offered only when none of them can take the order
  if (all.some((q) => q.courier_id !== 'fez')) all = all.filter((q) => q.courier_id !== 'fez');
  const list = all.sort((a, b) => a.price - b.price).slice(0, 6);
  if (!list.length) {
    const why = got.find((g) => g.status === 'rejected' && g.reason instanceof Say);
    if (why) throw why.reason;
    for (const g of got) if (g.status === 'rejected') console.error('quotes: ' + (g.reason?.message || g.reason));
    throw say('No courier can take this order right now. Try again later or use your own rider.');
  }
  list[0].cheapest = true;
  return list;
}

// ---------- Fez ----------

// The 36 states and FCT as Fez names them, and the towns people write instead of the state.
const STATES = ['Abia', 'Adamawa', 'Akwa Ibom', 'Anambra', 'Bauchi', 'Bayelsa', 'Benue', 'Borno', 'Cross River', 'Delta', 'Ebonyi',
  'Edo', 'Ekiti', 'Enugu', 'FCT', 'Gombe', 'Imo', 'Jigawa', 'Kaduna', 'Kano', 'Katsina', 'Kebbi', 'Kogi', 'Kwara', 'Lagos', 'Nasarawa',
  'Niger', 'Ogun', 'Ondo', 'Osun', 'Oyo', 'Plateau', 'Rivers', 'Sokoto', 'Taraba', 'Yobe', 'Zamfara'];
const TOWNS = [
  [/\b(abuja|wuse|maitama|garki|asokoro|gwarinpa|jabi|kubwa|lugbe|utako|wuye|katampe|lokogoma|apo|gwagwalada|nyanya|karu|federal capital)\b/, 'FCT'],
  [/\b(port ?harcourt|ph city|rumuokoro|rumuola|trans ?amadi|choba|eleme|obio)\b/, 'Rivers'],
  [/\b(ibadan|ogbomoso|ogbomosho|oyo town|iseyin|saki)\b/, 'Oyo'],
  [/\b(abeokuta|ijebu|sagamu|shagamu|ota|sango|mowe|ibafo|akute|ifo|arepo|magboro|ojodu abiodun|agbara|ilaro|alagbole)\b/, 'Ogun'],
  [/\b(benin city|benin)\b/, 'Edo'],
  [/\b(asaba|warri|sapele|ughelli|effurun)\b/, 'Delta'],
  [/\b(onitsha|awka|nnewi)\b/, 'Anambra'],
  [/\b(owerri|orlu|okigwe)\b/, 'Imo'],
  [/\b(uyo|eket|ikot ekpene)\b/, 'Akwa Ibom'],
  [/\b(calabar)\b/, 'Cross River'],
  [/\b(akure|ondo town|owo)\b/, 'Ondo'],
  [/\b(osogbo|oshogbo|ile[ -]?ife|ilesa|ilesha)\b/, 'Osun'],
  [/\b(ilorin|offa)\b/, 'Kwara'],
  [/\b(lokoja)\b/, 'Kogi'],
  [/\b(jos)\b/, 'Plateau'],
  [/\b(zaria)\b/, 'Kaduna'],
  [/\b(nsukka)\b/, 'Enugu'],
  [/\b(aba|umuahia)\b/, 'Abia'],
  [/\b(abakaliki)\b/, 'Ebonyi'],
  [/\b(ado[ -]?ekiti)\b/, 'Ekiti'],
  [/\b(yenagoa)\b/, 'Bayelsa'],
  [/\b(makurdi)\b/, 'Benue'],
  [/\b(minna|suleja)\b/, 'Niger'],
  [/\b(lafia|keffi)\b/, 'Nasarawa'],
  [/\b(lekki|ikeja|yaba|surulere|ajah|ikorodu|ikoyi|victoria island|festac|apapa|agege|alimosho|oshodi|isolo|mushin|gbagada|ketu|ojota|ogba|magodo|maryland|egbeda|ikotun|igando|ipaja|ojo|badagry|epe|sangotedo|ebute metta|shomolu|somolu|bariga|ilupeju|oniru|obalende|idumota|ojodu|berger|opebi|oregun|ikota|chevron|osapa|agungi|jakande|okota|ejigbo|idimu|amuwo|satellite town|mile 2|abule egba|ifako|ijaiye|ijora|alaba|anthony|palmgrove|omole|banana island|dolphin estate)\b/, 'Lagos'],
];
// The state in an address ("12 Allen Avenue, Ikeja" -> "Lagos"), or null when it can't be told. A state named in the address
// wins (the one named last), then the town named last.
export function stateIn(...texts) {
  const t = ' ' + texts.filter(Boolean).join(', ').toLowerCase().replace(/[^a-z ,.-]+/g, ' ').replace(/\s+/g, ' ') + ' ';
  let best = null, at = -1;
  for (const s of STATES) {
    const name = s === 'FCT' ? '(?:fct|f\\.c\\.t)' : s.toLowerCase();
    const re = new RegExp('[ ,.]' + name + '(?: state)?[ ,.]', 'g');
    for (const m of t.matchAll(re)) if (m.index > at) {
      at = m.index;
      best = s;
    }
  }
  if (best) return best;
  // otherwise the town named last ("Lagos-Ibadan Expressway, Mowe" is in Ogun)
  for (const [re, s] of TOWNS) for (const m of t.matchAll(new RegExp(re.source, 'g'))) if (m.index > at) {
    at = m.index;
    best = s;
  }
  return best;
}

// Rough parcel weight for Fez (whole kilograms): half a kilo an item, at least 1.
const fezWeight = (items) => Math.max(1, Math.ceil((items || []).reduce((n, i) => n + Number(i.qty || 1), 0) * 0.5));

// Fez's price for an order: door to door, from the shop's address to the customer's, priced by the two states.
async function fezQuotes(api, info) {
  const { order, shop, items, margin } = info;
  const from = stateIn(shop.pickup_address, shop.location);
  const to = stateIn(order.area, order.address);
  if (!from || !to) return [];
  let d;
  try {
    d = await api.fez('/order/cost', { state: to, pickUpState: from, weight: fezWeight(items) });
  } catch (e) {
    if (e instanceof Say) throw e;
    console.error('fez cost: ' + e.message);
    return [];
  }
  const total = Number(d?.totalCost ?? (Number(d?.cost?.cost || 0) + Number(d?.vat?.vatAmount || 0) + Number(d?.surcharge?.totalAmount || 0)));
  if (!(total > 0)) return [];
  return [{
    courier_id: 'fez', service_code: 'door', name: 'Fez Delivery', image: null,
    cost: Math.round(total), price: roundUp(total + Number(margin || 0)),
    eta: null, eta_text: from === to ? 'Within 1–2 days' : 'Within 2–5 days',
    token: null, from_state: from, to_state: to,
  }];
}

// Books Fez: it collects from the shop's address, with the shop as the sender the customer sees.
async function fezBook(sql, api, quote, info) {
  const { order, shop, items } = info;
  const from = quote.from_state || stateIn(shop.pickup_address, shop.location);
  const to = quote.to_state || stateIn(order.area, order.address);
  if (!from || !to) throw say('Fez couldn’t tell the state from the addresses. Add the city and state, or use your own rider.');
  const id = 'SD' + order.id + '-' + Date.now().toString(36).toUpperCase();
  const address = order.area && !order.address.toLowerCase().includes(String(order.area).toLowerCase()) ? order.address + ', ' + order.area : order.address;
  const what = (items || []).map((i) => i.qty + ' × ' + i.name).join(', ');
  let d;
  try {
    d = await api.fez('/order', [{
      recipientAddress: address.slice(0, 250), recipientState: to, recipientName: String(order.name).slice(0, 80), recipientPhone: order.phone,
      ...(order.email ? { recipientEmail: order.email } : {}),
      uniqueID: id, BatchID: id,
      itemDescription: what.slice(0, 250) || 'Order #' + order.id,
      additionalDetails: ('Order #' + order.id + ' from ' + shop.name + ' (ShopDesk)').slice(0, 250),
      valueOfItem: String((items || []).reduce((n, i) => n + Number(i.price) * Number(i.qty), 0)),
      weight: fezWeight(items),
      pickUpState: from, pickUpAddress: String(shop.pickup_address).slice(0, 250),
      thirdparty: 'true', senderName: String(shop.name).slice(0, 80), senderAddress: String(shop.pickup_address).slice(0, 250), senderPhone: shop.phone || '',
    }]);
  } catch (e) {
    if (e instanceof Say) throw e;
    if (/balance|insufficient|fund|wallet/i.test(e.message)) return walletLow(sql, 'Fez', e.message);
    console.error('fez book: ' + e.message);
    throw say('Fez couldn’t be booked right now. Try again shortly, or use your own rider.');
  }
  const no = d?.orderNos?.[id] || Object.values(d?.orderNos || {})[0];
  if (!no) throw say('Fez couldn’t be booked right now. Try again shortly, or use your own rider.');
  return {
    provider: 'fez', sb_order: String(no), courier: 'Fez Delivery', courier_phone: '', status: 'pending',
    tracking_url: null, tracking_code: String(no), cost: Math.round(Number(quote.cost || 0)), eta: quote.eta || null,
  };
}

// Fez's order statuses in the words the app already shows (see shipStatus in src/lib/moneyApi.js).
export function fezStatus(x) {
  const st = String(x || '').toLowerCase();
  if (/^delivered|delivery successful/.test(st)) return 'delivered';
  if (/cancel/.test(st)) return 'cancelled';
  if (/return/.test(st)) return 'returned';
  if (/out for delivery|with rider/.test(st)) return 'out_for_delivery';
  if (/picked[\s-]?up/.test(st)) return /pending/.test(st) ? 'pending' : 'picked_up';
  if (/assigned/.test(st)) return 'rider_assigned';
  if (/^pending|drop[\s-]?off|awaiting/.test(st)) return 'pending';
  if (/dispatch|transit|arrived|hub|sort/.test(st)) return 'in_transit';
  return st.replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, '').slice(0, 40) || 'pending';
}

// What Fez says about an order, in the shape money_ship_update takes.
export function fezUpdate(d) {
  const o = d?.order || {};
  const steps = (Array.isArray(d?.history) ? d.history : [])
    .map((x) => ({ status: String(x.statusDescription || x.orderStatus || '').slice(0, 80), at: validDate(x.statusCreationDate) }))
    .filter((x) => x.status)
    .sort((a, b) => String(a.at || '').localeCompare(String(b.at || '')))
    .slice(-20);
  return {
    status: fezStatus(o.orderStatus),
    ...(steps.length ? { steps } : {}),
  };
}

async function fezTrack(sql, api, no) {
  const d = await api.fez('/order/track/' + encodeURIComponent(no));
  return sql`select public.money_ship_update(${no}, ${sql.json(fezUpdate(d))})`;
}

// Door to door only: the courier collects from the shop and brings it to the customer's door. Services where the shop has to
// drop the parcel at the courier's office, or the customer has to collect it from a centre, are left out.
const NOT_DOOR = /drop[\s_-]?off|terminal|\bhub\b|cent(er|re)|station|collection point|pick[\s_-]?up point|walk[\s_-]?in|self[\s_-]?(pick|collect)|office pick/i;
export function doorToDoor(c) {
  if (/drop/i.test(String(c.service_type || ''))) return false;
  const words = [c.courier_name, c.service_code, c.service_type, c.delivery_eta, c.pickup_eta, c.info, c.description].filter(Boolean).join(' ');
  return !NOT_DOOR.test(words);
}

async function createLabel(api, q) {
  return api.ship('/shipping/labels', { request_token: q.token, service_code: q.service_code, courier_id: q.courier_id });
}

// Books the courier. If the saved prices have expired or that courier is no longer free, it gets fresh prices and books the
// same courier again.
export async function bookCourier(sql, api, quote, info) {
  if (quote.courier_id === 'fez') return fezBook(sql, api, quote, info);
  let label;
  try {
    label = await createLabel(api, quote);
  } catch (e) {
    if (e instanceof Say) throw e;
    if (/balance|insufficient|fund/i.test(e.message)) return walletLow(sql, 'Shipbubble', e.message);
    console.error('label (saved prices): ' + e.message);
    const fresh = await fetchQuotes(sql, api, info);
    const again = fresh.find((q) => q.courier_id === quote.courier_id && q.service_code === quote.service_code);
    if (!again) throw say(quote.name + ' can’t take this order now. Use your own rider, or ask ShopDesk to change the courier.');
    try {
      label = await createLabel(api, again);
      quote = again;
    } catch (e2) {
      if (/balance|insufficient|fund/i.test(e2.message)) return walletLow(sql, 'Shipbubble', e2.message);
      console.error('label (fresh prices): ' + e2.message);
      throw say('The courier couldn’t be booked right now. Try again shortly, or use your own rider.');
    }
  }
  return {
    provider: 'shipbubble',
    sb_order: String(label.order_id),
    courier: label.courier?.name || quote.name,
    courier_phone: String(label.courier?.phone || '').slice(0, 20),
    status: label.status || 'pending',
    tracking_url: label.tracking_url || null,
    cost: Math.round(Number(label.payment?.shipping_fee || quote.cost || 0)),
    eta: quote.eta || null,
  };
}

async function walletLow(sql, who, why) {
  console.error('courier wallet (' + who + '): ' + why);
  await sql`select public.notify_admins('courier_wallet', 'Top up the courier wallet', ${'A shop tried to book ShopDesk Delivery but the ' + who + ' wallet is too low.'}, '/admin#money')`.catch(() => {});
  throw say('ShopDesk Delivery can’t book right now. We have been told and are fixing it. Use your own rider if it can’t wait.');
}

// What the courier service says about a shipment, in the shape money_ship_update takes.
export function shipmentUpdate(s) {
  const steps = (s.package_status || [])
    .map((x) => ({ status: String(x.status || '').slice(0, 80), at: validDate(x.datetime) }))
    .filter((x) => x.status)
    .slice(-20);
  const r = s.courier?.rider_info;
  const rider = r && (r.name || r.phone) ? { name: String(r.name || '').slice(0, 60), phone: String(r.phone || '').slice(0, 20) } : null;
  return {
    status: String(s.status || '').toLowerCase().slice(0, 40),
    ...(steps.length ? { steps } : {}),
    ...(s.tracking_url ? { tracking_url: s.tracking_url } : {}),
    ...(s.courier?.tracking_code ? { tracking_code: String(s.courier.tracking_code) } : {}),
    ...(rider ? { rider } : {}),
  };
}

// ---------- Pay online ----------

// The banks a shop can pick (src/vendor/shopForm.jsx), matched to the names in Paystack's bank list.
const BANKS = {
  OPay: /opay|paycom/i, Moniepoint: /moniepoint/i, Kuda: /kuda/i, PalmPay: /palmpay/i,
  'Access Bank': /^access bank/i, Carbon: /carbon/i, Citibank: /citi ?bank/i, Ecobank: /ecobank/i, FairMoney: /fairmoney/i,
  FCMB: /first city monument|fcmb/i, 'Fidelity Bank': /^fidelity/i, 'First Bank': /^first bank/i, 'Globus Bank': /globus/i,
  GTBank: /guaranty trust|gtbank/i, 'Jaiz Bank': /jaiz/i, 'Keystone Bank': /keystone/i, 'Lotus Bank': /lotus/i,
  'Optimus Bank': /optimus/i, Paga: /^paga/i, 'Parallex Bank': /parallex/i, 'Polaris Bank': /polaris/i,
  'PremiumTrust Bank': /premium ?trust/i, 'Providus Bank': /providus/i, 'Signature Bank': /signature/i,
  'Stanbic IBTC': /stanbic/i, 'Standard Chartered': /standard chartered/i, 'Sterling Bank': /^sterling/i,
  'SunTrust Bank': /suntrust/i, 'TAJ Bank': /^taj/i, 'Titan Trust Bank': /titan/i, UBA: /united bank for africa|^uba\b/i,
  'Union Bank': /^union bank/i, 'Unity Bank': /^unity/i, VFD: /vfd/i, 'Wema Bank': /wema/i, 'Zenith Bank': /zenith/i,
};
const bankLists = {};
// The bank's code at a gateway. The shortest matching name wins, so "Access Bank" is picked over "Access Bank (Diamond)".
export async function bankCode(api, bank, via = 'paystack') {
  const re = BANKS[bank];
  if (!re) return null;
  if (!bankLists[via])
    bankLists[via] =
      via === 'monnify' ? (await api.monnify('/api/v1/banks')) || []
      : via === 'flutterwave' ? (await api.flutterwave('/banks/NG')) || []
      : (await api.paystack('/bank?country=nigeria&perPage=200')) || [];
  const hits = bankLists[via].filter((b) => b.active !== false && (re.test(b.name || '') || re.test(b.slug || '')));
  hits.sort((a, b) => String(a.name).length - String(b.name).length);
  return hits[0]?.code || null;
}

// Bank codes in Nigerian account numbers (NUBAN): the last digit checks the first nine against the bank's code, so a number
// can only belong to a few of these banks. Phone-number accounts (OPay, PalmPay, Moniepoint, Kuda) are always tried.
const NUBAN = {
  'Access Bank': '044', Citibank: '023', Ecobank: '050', 'Fidelity Bank': '070', 'First Bank': '011', FCMB: '214',
  'Globus Bank': '103', GTBank: '058', 'Jaiz Bank': '301', 'Keystone Bank': '082', 'Polaris Bank': '076',
  'Providus Bank': '101', 'Stanbic IBTC': '221', 'Standard Chartered': '068', 'Sterling Bank': '232', 'SunTrust Bank': '100',
  'TAJ Bank': '302', 'Titan Trust Bank': '102', UBA: '033', 'Union Bank': '032', 'Unity Bank': '215', 'Wema Bank': '035',
  'Zenith Bank': '057',
};
const WEIGHTS = [3, 7, 3, 3, 7, 3, 3, 7, 3, 3, 7, 3];
export function nubanOk(code, num) {
  const s = code + num.slice(0, 9);
  let t = 0;
  for (let i = 0; i < 12; i++) t += Number(s[i]) * WEIGHTS[i];
  return (10 - (t % 10)) % 10 === Number(num[9]);
}
export const likelyBanks = (num) => [
  'OPay', 'PalmPay', 'Moniepoint', 'Kuda',
  ...Object.keys(NUBAN).filter((b) => nubanOk(NUBAN[b], num)),
];

// Looks the account up at each bank; returns the ones where it exists, with the account name.
// The gateway that looks up account names: the first one with live keys (test keys can't look up real accounts).
export const lookupVia = (api) =>
  ['paystack', 'flutterwave', 'monnify'].find((g) => api.modeOf(g) === 'live' && (g !== 'monnify' || (api.get('MONNIFY_SECRET_KEY') && api.get('MONNIFY_CONTRACT_CODE')))) || null;

export async function findAccount(api, num, banks, via = lookupVia(api) || 'paystack') {
  const found = await Promise.all(
    banks.map(async (b) => {
      try {
        const code = await bankCode(api, b, via);
        if (!code) return null;
        const d =
          via === 'flutterwave' ? await api.flutterwave('/accounts/resolve', { account_number: num, account_bank: code })
          : via === 'monnify' ? await api.monnify('/api/v1/disbursements/account/validate?accountNumber=' + num + '&bankCode=' + encodeURIComponent(code))
          : await api.paystack('/bank/resolve?account_number=' + num + '&bank_code=' + encodeURIComponent(code));
        const name = d && (d.account_name || d.accountName);
        return name ? { bank: b, account_name: String(name).trim().slice(0, 60) } : null;
      } catch (e) {
        return null;
      }
    }),
  );
  return found.filter(Boolean);
}

// At most 20 account checks per person every 10 minutes (each check asks the gateway a few times).
const checks = new Map();
function allowCheck(uid) {
  const now = Date.now();
  const recent = (checks.get(uid) || []).filter((t) => now - t < 600000);
  if (recent.length >= 20) return false;
  recent.push(now);
  checks.set(uid, recent);
  return true;
}

export async function ensureSubaccount(sql, api, shop) {
  const want = shop.bank + ':' + shop.account_number;
  if (shop.subaccount && shop.subaccount_for === want) return shop.subaccount;
  const code = await bankCode(api, shop.bank);
  if (!code || !/^\d{10}$/.test(shop.account_number || '')) throw say('This shop can’t take online payments yet. Pay by transfer to the account below.');
  const body = { business_name: String(shop.name).slice(0, 100), settlement_bank: code, account_number: shop.account_number, percentage_charge: 0 };
  let d;
  try {
    d = shop.subaccount ? await api.paystack('/subaccount/' + shop.subaccount, body, 'PUT') : await api.paystack('/subaccount', body);
  } catch (e) {
    if (e instanceof Say) throw e;
    console.error('subaccount: ' + e.message);
    throw say('This shop can’t take online payments yet. Pay by transfer to the account below.');
  }
  const sub = d?.subaccount_code || shop.subaccount;
  await sql`update public.shops set paystack_subaccount = ${sub}, paystack_for = ${want} where id = ${shop.id}`;
  return sub;
}

const NOT_YET = 'This shop can’t take online payments yet. Pay by transfer to the account below.';
// The shop's payout account at Monnify or Flutterwave: made once from its bank details (again if they change).
export async function payoutFor(sql, api, shop, via) {
  const want = shop.bank + ':' + shop.account_number;
  const have = (await sql`select code, for_account from public.shop_payouts where shop_id = ${shop.id}::uuid and provider = ${via}`)[0];
  if (have && have.for_account === want) return have.code;
  let made;
  try {
    const code = await bankCode(api, shop.bank, via);
    if (!code) throw Object.assign(say(NOT_YET), { detail: NAMES[via] + ' has no bank called ' + shop.bank });
    if (!/^\d{10}$/.test(shop.account_number || '')) throw say(NOT_YET);
    const owner = (await sql`select u.email, s.whatsapp from public.shops s left join auth.users u on u.id = s.owner_id where s.id = ${shop.id}::uuid`)[0] || {};
    if (via === 'monnify') {
      const d = await api.monnify('/api/v1/sub-accounts', [
        { currencyCode: 'NGN', bankCode: code, accountNumber: shop.account_number, email: owner.email || 'shop@shopdesk.com.ng', defaultSplitPercentage: 0 },
      ]);
      made = (Array.isArray(d) ? d[0] : d)?.subAccountCode;
    } else {
      const d = await api.flutterwave('/subaccounts', {
        account_bank: code, account_number: shop.account_number, business_name: String(shop.name).slice(0, 100),
        business_email: owner.email || 'shop@shopdesk.com.ng',
        business_mobile: String(owner.whatsapp || '').replace(/\D/g, '') || '08000000000', country: 'NG', split_type: 'flat', split_value: 0,
      });
      made = d?.subaccount_id;
    }
  } catch (e) {
    if (e instanceof Say) throw e;
    console.error(via + ' payout account: ' + e.message);
    throw Object.assign(say(NOT_YET), { detail: 'payout account: ' + String(e.body?.message || e.message).slice(0, 150) });
  }
  if (!made) throw say(NOT_YET);
  await sql`insert into public.shop_payouts (shop_id, provider, code, for_account) values (${shop.id}::uuid, ${via}, ${made}, ${want})
    on conflict (shop_id, provider) do update set code = excluded.code, for_account = excluded.for_account, updated_at = now()`;
  return made;
}

// The money in one payment: the customer pays the goods (and delivery) plus ShopDesk's fee plus the card fee (when the
// customer pays it). The shop's share is exactly what it's owed; ShopDesk keeps the delivery part and the fees.
// debt_part: what the shop owes back for a refund ShopDesk made for it, kept from its share this time.
const totals = (r) => {
  const fee = Number(r.fee || 0), service = Number(r.service || 0), debt = Number(r.debt_part || 0);
  return { fee, service, total: r.amount + fee + service, shopShare: r.amount - r.delivery_part - debt, ours: r.delivery_part + debt + fee + service };
};

// Each gateway: start a payment (its page's address), and check one (paid kobo, or its status).
const GATE = {
  paystack: {
    async start(sql, api, r, back, ref) {
      // With a test key there is no split: Paystack won't make subaccounts for a business it hasn't activated, and test
      // money never settles anyway. The whole test payment goes to ShopDesk's test balance.
      const { fee, service, total, ours, shopShare } = totals(r);
      // nothing for the shop this time (all of it covers what it owes): no split
      const sub = api.testKey() || shopShare <= 0 ? null : await ensureSubaccount(sql, api, r.shop);
      const body = {
        email: r.email,
        amount: total * 100,
        currency: 'NGN',
        reference: ref,
        ...(sub && { subaccount: sub, bearer: fee > 0 || (r.delivery_part > 0 && r.fee_by === 'shopdesk') ? 'account' : 'subaccount' }),
        callback_url: SITE + back,
        ...(r.how === 'bank' && { channels: ['bank_transfer'] }),
        ...(r.how === 'card' && { channels: ['card'] }),
        metadata: { order_id: r.order_id, shop: r.shop.slug, delivery_part: r.delivery_part, card_fee: fee, shopdesk_fee: service, cancel_action: SITE + back },
      };
      if (sub && ours > 0) body.transaction_charge = ours * 100;
      return { url: (await api.paystack('/transaction/initialize', body)).authorization_url, split: !!sub };
    },
    async verify(api, ref) {
      const d = await api.paystack('/transaction/verify/' + encodeURIComponent(ref));
      if (d?.status !== 'success' || (d.currency && d.currency !== 'NGN')) return { status: d?.status || 'unknown' };
      return { kobo: Number(d.amount), id: d.id ? String(d.id) : null };
    },
    async refund(api, p) {
      await api.paystack('/refund', { transaction: p.reference, amount: p.refund_amount * 100 });
    },
  },
  monnify: {
    async start(sql, api, r, back, ref) {
      const { total, shopShare } = totals(r);
      const sub = api.testMode('monnify') || shopShare <= 0 ? null : await payoutFor(sql, api, r.shop, 'monnify');
      const d = await api.monnify('/api/v1/merchant/transactions/init-transaction', {
        amount: total,
        customerName: 'ShopDesk customer',
        customerEmail: r.email,
        paymentReference: ref,
        paymentDescription: 'Order from ' + r.shop.name,
        currencyCode: 'NGN',
        contractCode: api.get('MONNIFY_CONTRACT_CODE'),
        redirectUrl: SITE + back,
        paymentMethods: r.how === 'bank' ? ['ACCOUNT_TRANSFER'] : r.how === 'card' ? ['CARD'] : ['CARD', 'ACCOUNT_TRANSFER', 'USSD'],
        metaData: { order_id: String(r.order_id), shop: r.shop.slug },
        // the shop gets exactly its share and pays none of Monnify's fee
        ...(sub && { incomeSplitConfig: [{ subAccountCode: sub, splitAmount: shopShare, feePercentage: 0, feeBearer: false }] }),
      });
      return { url: d.checkoutUrl, split: !!sub };
    },
    async verify(api, ref) {
      const d = await api.monnify('/api/v2/merchant/transactions/query?paymentReference=' + encodeURIComponent(ref));
      if (String(d?.paymentStatus).toUpperCase() !== 'PAID' || (d.currencyCode && d.currencyCode !== 'NGN')) return { status: String(d?.paymentStatus || 'unknown').toLowerCase() };
      return { kobo: Math.round(Number(d.amountPaid) * 100), id: d.transactionReference || null };
    },
    async refund(api, p) {
      if (!p.gateway_id) throw new Error('no Monnify transaction reference');
      await api.monnify('/api/v1/refunds/initiate-refund', {
        transactionReference: p.gateway_id, refundReference: p.refund_ref || 'R' + p.reference, refundAmount: p.refund_amount,
        refundReason: p.refund_reason || 'Paid twice or after the order closed', customerNote: 'Refund from ShopDesk',
      });
    },
  },
  flutterwave: {
    async start(sql, api, r, back, ref) {
      const { total, shopShare } = totals(r);
      const sub = api.testMode('flutterwave') || shopShare <= 0 ? null : await payoutFor(sql, api, r.shop, 'flutterwave');
      const d = await api.flutterwave('/payments', {
        tx_ref: ref,
        amount: total,
        currency: 'NGN',
        redirect_url: SITE + back,
        customer: { email: r.email },
        customizations: { title: r.shop.name },
        ...(r.how && { payment_options: r.how === 'bank' ? 'banktransfer' : 'card' }),
        meta: { order_id: r.order_id, shop: r.shop.slug },
        // flat_subaccount: the shop gets exactly its share; Flutterwave's fee comes out of ShopDesk's part
        ...(sub && { subaccounts: [{ id: sub, transaction_charge_type: 'flat_subaccount', transaction_charge: shopShare }] }),
      });
      return { url: d.link, split: !!sub };
    },
    async verify(api, ref) {
      const d = await api.flutterwave('/transactions/verify_by_reference?tx_ref=' + encodeURIComponent(ref));
      if (d?.status !== 'successful' || (d.currency && d.currency !== 'NGN')) return { status: d?.status || 'unknown' };
      return { kobo: Math.round(Number(d.amount) * 100), id: d.id ? String(d.id) : null };
    },
    async refund(api, p) {
      if (!p.gateway_id) throw new Error('no Flutterwave transaction id');
      await api.flutterwave('/transactions/' + encodeURIComponent(p.gateway_id) + '/refund', { amount: p.refund_amount });
    },
  },
};

// back: the page the gateway returns to (the order page, or the pay link page). via: which gateway.
export async function startPayment(sql, api, r, back, ref, via = 'paystack') {
  const g = GATE[via];
  if (!g) throw say('Pick a way to pay.');
  await sql`update public.online_payments set provider = ${via} where reference = ${ref}`;
  try {
    const s = await g.start(sql, api, r, back, ref);
    await sql`update public.online_payments set split = ${!!s.split} where reference = ${ref}`;
    return { url: s.url, reference: ref };
  } catch (e) {
    // kept in your Log, so you can see why a gateway was skipped
    const why = String(e.detail || e.body?.message || e.message || e).slice(0, 200);
    console.error(via + ' start: ' + why);
    await sql`insert into public.audit_log (actor, action, shop_id, detail) values (null, 'pay_start_failed', ${r.shop.id}::uuid,
      ${NAMES[via] + ' could not start a payment for order #' + r.order_id + ': ' + why})`.catch(() => {});
    if (e instanceof Say) throw e;
    throw say(`Paying with ${NAMES[via]} isn’t working right now. Try another way to pay.`);
  }
}

// how: 'bank' (a one-time account number to transfer to from any bank app) or 'card' (debit card). The customer never picks a gateway: ShopDesk starts
// the payment with the first one that works, in the order Admin has them, so one being down never stops a payment.
async function startFirst(sql, api, r, back, ref, ways, how) {
  const run = { ...r, how: how === 'bank' || how === 'card' ? how : null };
  for (let i = 0; i < ways.length; i++) {
    try {
      return await startPayment(sql, api, run, back, ref, ways[i]);
    } catch (e) {
      if (!(e instanceof Say) || i === ways.length - 1) throw ways.length > 1 && e instanceof Say ? say('Paying online isn’t working right now. Pay straight to the shop, or try again in a few minutes.') : e;
    }
  }
  throw say('Paying online isn’t on yet. Pay by transfer for now.');
}

// Checks with the gateway that took the payment, then marks the order paid. Safe to run more than once.
export async function confirmPayment(sql, api, ref) {
  const via = (await sql`select provider from public.online_payments where reference = ${ref}`)[0]?.provider || 'paystack';
  let v;
  try {
    v = await GATE[via].verify(api, ref);
  } catch (e) {
    if (e instanceof Say) throw e;
    if (e.http === 404 || e.http === 400) return { paid: false, status: 'unknown' };
    throw say('Couldn’t check the payment yet. Refresh in a moment.');
  }
  if (!v.kobo) return { paid: false, status: v.status || 'unknown' };
  if (v.id) await sql`update public.online_payments set gateway_id = ${v.id} where reference = ${ref} and gateway_id is null`;
  const r = (await sql`select public.money_paid(${ref}, ${v.kobo}::bigint) as r`)[0].r;
  if (r.refund > 0) await refund(sql, api, ref);
  if (r.short) return { paid: false, status: 'short' }; // less than was due: it goes back and the order stays unpaid
  return { paid: true, order_id: r.order_id };
}

// Money that has to go back to the customer goes back through the gateway that took it. If that fails, you're alerted.
export async function refund(sql, api, ref) {
  const p = (await sql`select * from public.online_payments where reference = ${ref}`)[0];
  if (!p || p.refund_status !== 'due' || !(p.refund_amount > 0)) return;
  let ok = true, note = '';
  try {
    await GATE[p.provider].refund(api, p);
  } catch (e) {
    ok = false;
    note = String(e.body?.message || e.message || 'refund failed').slice(0, 180);
    console.error('refund ' + ref + ': ' + note);
  }
  await sql`select public.money_refund_result(${ref}, ${ok}, ${note || null})`;
}

// Refunds waiting to go back (from refund_online in the database): each is claimed first, so it is never sent twice.
// A refund that fails is not tried again by itself: you are alerted, and can try it again from Payments & delivery.
export async function sendRefunds(sql, api, limit = 10) {
  const rows = await sql`update public.refunds r set status = 'sending'
    where r.id in (select id from public.refunds where status = 'due' order by id limit ${limit} for update skip locked)
    returning r.id, r.amount, r.reason, r.payment_ref`;
  let sent = 0;
  for (const r of rows) {
    const p = (await sql`select * from public.online_payments where reference = ${r.payment_ref}`)[0];
    let ok = true, note = '';
    try {
      if (!p || !GATE[p.provider]) throw new Error('payment not found');
      await GATE[p.provider].refund(api, { ...p, refund_amount: r.amount, refund_ref: 'RF' + r.id + '-' + p.reference, refund_reason: r.reason || 'Refund' });
      sent++;
    } catch (e) {
      ok = false;
      note = String(e.body?.message || e.message || 'refund failed').slice(0, 180);
      console.error('refund ' + r.id + ': ' + note);
    }
    await sql`select public.money_refund_sent(${r.id}::bigint, ${ok}, ${note || null})`;
  }
  return { claimed: rows.length, sent };
}

// Asks the courier to cancel a booking that hasn't been picked up. Fez: DELETE /order. Shipbubble: cancel the label.
async function cancelCourier(api, provider, no) {
  if (provider === 'fez') return api.fez('/order', { orderNo: no }, 'DELETE');
  return api.ship('/shipping/labels/cancel/' + encodeURIComponent(no), {}, 'POST');
}

// The same names, spelt the same, none missing or extra, in any order (same rule as same_names in the database).
const nameKey = (t) => String(t || '').toUpperCase().replace(/[^A-Z]+/g, ' ').trim().split(/\s+/).filter(Boolean).sort().join(' ');
export const sameNames = (a, b) => !!nameKey(a) && nameKey(a) === nameKey(b);

// A payment already started for this order may have gone through (the customer pays, the page is slow, they tap Pay
// again): check those first, so the same order is never paid twice.
async function paidAlready(sql, api, where) {
  const id = (await sql`select o.id from public.orders o where ${where}`)[0]?.id;
  if (!id) return false;
  const refs = (await sql`select public.money_open_refs(${id}) as r`)[0]?.r || [];
  for (const ref of refs) {
    try {
      if ((await confirmPayment(sql, api, ref)).paid) return true;
    } catch (e) {
      console.error('check ' + ref + ': ' + e.message);
    }
  }
  return false;
}

// ---------- Requests ----------

async function whoIs(req, env, fetcher) {
  const auth = req.headers.get('authorization') || '';
  const tok = auth.replace(/^Bearer\s+/i, '');
  const anon = env('SUPABASE_ANON_KEY');
  if (!tok || tok === anon) return null;
  try {
    const r = await fetcher(env('SUPABASE_URL') + '/auth/v1/user', { headers: { Authorization: 'Bearer ' + tok, apikey: anon } });
    if (!r.ok) return null;
    return (await r.json()).id || null;
  } catch (e) {
    return null;
  }
}

// Runs the database steps as the person asking, so the same checks apply as in the app.
const asUser = (sql, uid, fn) =>
  sql.begin(async (tx) => {
    await tx`select set_config('request.jwt.claim.sub', ${uid || ''}, true)`;
    return fn(tx);
  });
const one = async (q) => (await q)[0]?.r;

// The gateway for this payment: one Admin has switched on (a test shop can use any), and with test keys only test shops.
async function gatewayFor(sql, api, asked, where, missing = 'Order not found.') {
  const via = GATEWAYS.includes(asked) ? asked : 'paystack';
  const t = (await sql`select s.pay_test, st.pay_gateways from public.orders o join public.shops s on s.id = o.shop_id
    cross join public.settings st where ${where} and st.id = 1`)[0];
  if (!t) throw say(missing);
  if (!t.pay_test && !(t.pay_gateways || ['paystack']).includes(via)) throw say(`Paying with ${NAMES[via]} isn’t on. Pick another way to pay.`);
  if (api.testMode(via) && !t.pay_test) throw say('Paying online isn’t on yet. Pay by transfer for now.');
  return via;
}

// Every gateway this payment can use, in Admin's order: switched on (a test shop can use any), with keys in, and with
// test keys only for test shops.
async function gatewaysFor(sql, api, where, missing) {
  const t = (await sql`select s.pay_test, st.pay_gateways from public.orders o join public.shops s on s.id = o.shop_id
    cross join public.settings st where ${where} and st.id = 1`)[0];
  if (!t) throw say(missing);
  const picked = GATEWAYS.filter((g) => (t.pay_gateways || ['paystack']).includes(g));
  // a test shop uses the ones Admin has switched on; only when none of those has keys, any that does
  const usable = (g) => api.modeOf(g);
  const on = t.pay_test && !picked.some(usable) ? GATEWAYS : picked;
  const ways = on.filter((g) => api.modeOf(g) && (!api.testMode(g) || t.pay_test));
  if (!ways.length) throw say('Paying online isn’t on yet. Pay by transfer for now.');
  return ways;
}

const ACTIONS = {
  async quote({ sql, api, uid, body }) {
    if (!uid) throw say('Sign in again.');
    const id = Number(body.order);
    const info = await asUser(sql, uid, (tx) => one(tx`select public.money_quote_info(${id}) as r`));
    const list = await fetchQuotes(sql, api, info);
    await asUser(sql, uid, (tx) => tx`select public.money_save_quotes(${id}, ${sql.json(list)})`);
    return { list: list.map(({ token, cost, ...q }) => q) };
  },

  async pick({ sql, uid, body }) {
    if (!uid) throw say('Sign in again.');
    const q = await asUser(sql, uid, (tx) => one(tx`select public.money_pick_quote(${Number(body.order)}, ${String(body.courier_id)}, ${String(body.service_code)}) as r`));
    return { name: q.name, price: q.price, eta: q.eta, eta_text: q.eta_text };
  },

  async book({ sql, api, uid, body }) {
    if (!uid) throw say('Sign in again.');
    const id = Number(body.order);
    const { quote, info } = await asUser(sql, uid, (tx) => one(tx`select public.money_book_info(${id}) as r`));
    const s = await bookCourier(sql, api, quote, info);
    await asUser(sql, uid, (tx) => tx`select public.money_save_shipment(${id}, ${sql.json(s)})`);
    return { courier: s.courier, tracking_url: s.tracking_url, status: s.status };
  },

  async track({ sql, api, uid, body }) {
    let row;
    if (body.token) {
      row = (await sql`select sh.sb_order, sh.provider, sh.updated_at from public.shipments sh join public.orders o on o.id = sh.order_id where o.public_token = ${String(body.token)}::uuid`)[0];
    } else {
      if (!uid) throw say('Sign in again.');
      const id = await asUser(sql, uid, (tx) => one(tx`select (public.owned_order(${Number(body.order)})).id as r`));
      row = (await sql`select sb_order, provider, updated_at from public.shipments where order_id = ${id}`)[0];
    }
    if (!row) return { shipment: null };
    // Ask the courier service at most once a minute per shipment; webhooks keep it up to date in between.
    if (Date.now() - new Date(row.updated_at).getTime() > 60000) {
      try {
        if (row.provider === 'fez') await fezTrack(sql, api, row.sb_order);
        else {
          const d = await api.ship('/shipping/labels/list/' + encodeURIComponent(row.sb_order));
          const s = (d?.results || [])[0];
          if (s) await sql`select public.money_ship_update(${row.sb_order}, ${sql.json(shipmentUpdate(s))})`;
        }
      } catch (e) {
        console.error('track: ' + e.message);
      }
    }
    const sh = (await sql`select courier, status, tracking_url, tracking_code, steps, rider from public.shipments where sb_order = ${row.sb_order}`)[0];
    return { shipment: sh || null };
  },

  // via: the gateway the customer picked (Paystack when not given)
  async pay({ sql, api, uid, body }) {
    const token = String(body.token || '');
    if (!/^[0-9a-f-]{36}$/i.test(token)) throw say('Order not found.');
    const where = sql`o.public_token = ${token}::uuid`;
    const ways = body.via ? [await gatewayFor(sql, api, body.via, where)] : await gatewaysFor(sql, api, where, 'Order not found.');
    if (await paidAlready(sql, api, where)) return { paid: true };
    const ref = 'SD' + Date.now().toString(36).toUpperCase() + '-' + crypto.randomUUID().slice(0, 8).toUpperCase();
    const r = await asUser(sql, uid, (tx) => one(tx`select public.money_start_payment(${token}::uuid, ${ref}) as r`));
    return startFirst(sql, api, r, '/o/' + token, ref, ways, body.how);
  },

  // Someone else pays with the pay link the customer sent them. No sign-in needed: the link is the secret. If they are
  // signed in to ShopDesk, Paystack's receipt goes to their account email; nobody is asked to type one.
  async paylink({ sql, api, uid, body }) {
    const pay = String(body.pay || '');
    if (!/^[0-9a-f-]{36}$/i.test(pay)) throw say('This pay link isn’t right. Ask for a new one.');
    const where = sql`o.pay_token = ${pay}::uuid`;
    const bad = 'This pay link isn’t right. Ask for a new one.';
    const ways = body.via ? [await gatewayFor(sql, api, body.via, where, bad)] : await gatewaysFor(sql, api, where, bad);
    if (await paidAlready(sql, api, where)) return { paid: true };
    const ref = 'SD' + Date.now().toString(36).toUpperCase() + '-' + crypto.randomUUID().slice(0, 8).toUpperCase();
    const r = (await sql`select public.money_start_link_payment(${pay}::uuid, ${ref}, ${uid || null}::uuid) as r`)[0].r;
    return startFirst(sql, api, r, '/pay/' + pay, ref, ways, body.how);
  },

  async check({ sql, api, body }) {
    const ref = String(body.reference || '');
    if (!/^SD[A-Z0-9-]{6,40}$/.test(ref)) return { paid: false, status: 'unknown' };
    const known = (await sql`select status from public.online_payments where reference = ${ref}`)[0];
    if (!known) return { paid: false, status: 'unknown' };
    if (known.status === 'paid') return { paid: true };
    return confirmPayment(sql, api, ref);
  },

  // Sends the refunds that are waiting (the database asks every 10 minutes; the app asks right after a refund is made).
  async refunds({ sql, api }) {
    return sendRefunds(sql, api);
  },

  // The courier hasn't picked up: cancel it with them and book the cheapest other courier. The customer's price stays.
  async recourier({ sql, api, uid, body }) {
    if (!uid) throw say('Sign in again.');
    const id = Number(body.order);
    const r = await asUser(sql, uid, (tx) => one(tx`select public.money_recourier_info(${id}) as r`));
    const list = await fetchQuotes(sql, api, r.info);
    const other = list.filter((q) => q.courier_id !== r.courier_id && q.name !== r.courier).sort((a, b) => a.cost - b.cost)[0];
    if (!other) throw say('No other courier can take it right now. Try again later, or use your own rider.');
    try {
      await cancelCourier(api, r.provider, r.sb_order);
    } catch (e) {
      if (e instanceof Say) throw e;
      console.error('courier cancel ' + r.sb_order + ': ' + e.message);
      await sql`select public.notify_admins('courier_late', 'Couldn’t cancel a courier', ${r.courier + ' · ' + r.sb_order + ': ' + String(e.message).slice(0, 120)}, '/admin#money')`.catch(() => {});
      throw say(r.courier + ' wouldn’t cancel it. ShopDesk has been told and will sort it out.');
    }
    await asUser(sql, uid, (tx) => tx`select public.money_unbook(${id}, ${sql.json(other)})`);
    const info = await asUser(sql, uid, (tx) => one(tx`select public.money_book_info(${id}) as r`));
    const s = await bookCourier(sql, api, info.quote, info.info);
    await asUser(sql, uid, (tx) => tx`select public.money_save_shipment(${id}, ${sql.json(s)})`);
    return { courier: s.courier, status: s.status };
  },

  // Admin: the name each shop's bank has on its account, beside the name the shop gave and the name on its ID.
  async bankcheck({ sql, api, uid }) {
    const admin = uid && (await asUser(sql, uid, (tx) => one(tx`select public.is_admin() as r`)));
    if (!admin) throw say('Not allowed.');
    if (!lookupVia(api)) throw say('Add live keys for Flutterwave, Paystack or Monnify first.');
    const shops = await sql`select id, name, slug, status, bank, account_number, account_name, id_name from public.shops
      where status in ('active', 'pending') and account_number ~ '^[0-9]{10}$' and bank <> 'Other bank' order by name`;
    const out = [];
    for (let i = 0; i < shops.length; i += 4) {
      const part = await Promise.all(shops.slice(i, i + 4).map(async (s) => {
        const found = (await findAccount(api, s.account_number, [s.bank]))[0];
        const bankName = found ? found.account_name : null;
        return {
          id: s.id, name: s.name, slug: s.slug, status: s.status, bank: s.bank, account: '••••' + s.account_number.slice(-4),
          saved: s.account_name, bank_name: bankName, id_name: s.id_name,
          ok: !!bankName && sameNames(bankName, s.account_name) && (!s.id_name || sameNames(bankName, s.id_name)),
        };
      }));
      out.push(...part);
    }
    return { shops: out };
  },

  // The shop typed its account number: which bank is it, and whose name is on it. bank: the one the shop picked, if any.
  async bank({ api, uid, body }) {
    if (!uid) throw say('Sign in again.');
    if (!lookupVia(api)) return { available: false };
    const num = String(body.account_number || '').replace(/\D/g, '');
    if (!/^\d{10}$/.test(num)) throw say('Enter the 10-digit account number.');
    if (!allowCheck(uid)) throw say('Too many checks. Try again in a few minutes.');
    const banks = body.bank && BANKS[body.bank] ? [body.bank] : likelyBanks(num);
    return { available: true, matches: await findAccount(api, num, banks) };
  },

  async status({ sql, api, uid }) {
    const admin = uid && (await asUser(sql, uid, (tx) => one(tx`select public.is_admin() as r`)));
    if (!admin) throw say('Not allowed.');
    const pk = api.get('PAYSTACK_SECRET_KEY'), sk = api.get('SHIPBUBBLE_API_KEY');
    const out = {
      paystack: { set: !!pk, mode: pk ? (pk.startsWith('sk_live_') ? 'live' : 'test') : null },
      monnify: { set: !!api.modeOf('monnify') && !!api.get('MONNIFY_SECRET_KEY') && !!api.get('MONNIFY_CONTRACT_CODE'), mode: api.modeOf('monnify') },
      flutterwave: { set: !!api.modeOf('flutterwave'), mode: api.modeOf('flutterwave') },
      courier: { set: !!sk, mode: sk ? (sk.startsWith('sb_prod_') ? 'live' : 'test') : null, balance: null },
      fez: { set: !!api.fezMode(), mode: api.fezMode() },
    };
    // Fez sends its updates to ShopDesk once it knows where: registered here, once each time the function starts
    if (api.fezMode()) {
      try {
        if (!fezHookSet) await api.fez('/webhooks/store', { webhook: api.get('SUPABASE_URL').replace(/\/+$/, '') + '/functions/v1/money?hook=fez' });
        fezHookSet = true;
        out.fez.hook = true;
      } catch (e) {
        console.error('fez status: ' + (e.http || '') + ' ' + e.message);
        out.fez.error = 'Couldn’t connect to Fez: ' + (e instanceof Say ? e.message : e.message || 'check the Fez keys.');
      }
    }
    if (sk) {
      try {
        const w = await api.ship('/shipping/wallet/balance');
        out.courier.balance = Math.round(Number(w?.balance || 0));
      } catch (e) {
        out.courier.error = 'Couldn’t read the wallet: ' + (e instanceof Say ? e.message : 'check the Shipbubble key.');
      }
    }
    return out;
  },
};

async function paystackHook(req, sql, api) {
  const raw = await req.text();
  const key = api.get('PAYSTACK_SECRET_KEY');
  if (!key || !same(hex(await hmac512(key, raw)), req.headers.get('x-paystack-signature') || '')) return json({ error: 'bad signature' }, 401);
  let ev;
  try {
    ev = JSON.parse(raw);
  } catch (e) {
    return json({ ok: true });
  }
  const ref = ev?.data?.reference;
  if (ev?.event === 'charge.success' && typeof ref === 'string' && ref.startsWith('SD')) {
    try {
      await confirmPayment(sql, api, ref);
    } catch (e) {
      console.error('paystack hook ' + ref + ': ' + e.message);
    }
  }
  return json({ ok: true });
}

// Monnify's and Flutterwave's webhooks. Nothing in the message is trusted: the payment is checked with the gateway itself
// (confirmPayment) before the order is marked paid. Flutterwave also sends the secret hash set on its dashboard.
async function gatewayHook(req, sql, api, via) {
  const raw = await req.text();
  if (via === 'flutterwave' && api.get('FLW_WEBHOOK_HASH') && !same(req.headers.get('verif-hash') || '', api.get('FLW_WEBHOOK_HASH'))) {
    return json({ error: 'bad signature' }, 401);
  }
  let ev;
  try {
    ev = JSON.parse(raw);
  } catch (e) {
    return json({ ok: true });
  }
  const ref = via === 'monnify' ? ev?.eventData?.paymentReference : ev?.data?.tx_ref || ev?.txRef;
  if (typeof ref === 'string' && /^SD[A-Z0-9-]{6,40}$/.test(ref)) {
    const known = (await sql`select provider, status from public.online_payments where reference = ${ref}`)[0];
    if (known && known.provider === via && known.status !== 'paid') {
      try {
        await confirmPayment(sql, api, ref);
      } catch (e) {
        // the gateway couldn't be reached to check it: answer with an error so the gateway sends the webhook again later
        console.error(via + ' hook ' + ref + ': ' + e.message);
        return json({ error: 'try again' }, 503);
      }
    }
  }
  return json({ ok: true });
}

async function shipbubbleHook(req, sql, api) {
  const raw = await req.text();
  const key = api.get('SHIPBUBBLE_API_KEY');
  const sig = req.headers.get('x-ship-signature') || '';
  if (!key) return json({ error: 'not set up' }, 401);
  const mac = await hmac512(key, raw);
  if (!same(hex(mac), sig.toLowerCase()) && !same(b64(mac), sig)) return json({ error: 'bad signature' }, 401);
  let ev;
  try {
    ev = JSON.parse(raw);
  } catch (e) {
    return json({ ok: true });
  }
  const s = ev?.data && typeof ev.data === 'object' ? ev.data : ev;
  const id = s?.order_id;
  if (id) {
    const u = shipmentUpdate(s);
    if (/cancel/i.test(ev?.event || '')) u.status = 'cancelled';
    try {
      await sql`select public.money_ship_update(${String(id)}, ${sql.json(u)})`;
    } catch (e) {
      console.error('shipbubble hook ' + id + ': ' + e.message);
    }
  }
  return json({ ok: true });
}

// Fez's webhook says an order changed. Nothing in the message is trusted: the order is looked up with Fez itself.
let fezHookSet = false;
async function fezHook(req, sql, api) {
  let ev;
  try {
    ev = JSON.parse(await req.text());
  } catch (e) {
    return json({ ok: true });
  }
  const no = String(ev?.orderNumber || ev?.orderNo || '').trim();
  if (/^[A-Za-z0-9-]{4,40}$/.test(no)) {
    const known = (await sql`select 1 from public.shipments where sb_order = ${no} and provider = 'fez'`)[0];
    if (known) {
      try {
        await fezTrack(sql, api, no);
      } catch (e) {
        console.error('fez hook ' + no + ': ' + e.message);
      }
    }
  }
  return json({ ok: true });
}

export async function handle(req, sql, opts = {}) {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'Use POST.' }, 405);
  const env = opts.env || ((k) => Deno.env.get(k));
  const fetcher = opts.fetch || fetch;
  const api = makeApi(env, fetcher);
  const hook = new URL(req.url).searchParams.get('hook');
  if (hook === 'paystack') return paystackHook(req, sql, api);
  if (hook === 'shipbubble') return shipbubbleHook(req, sql, api);
  if (hook === 'fez') return fezHook(req, sql, api);
  if (hook === 'monnify' || hook === 'flutterwave') return gatewayHook(req, sql, api, hook);

  let body = {};
  try {
    body = await req.json();
  } catch (e) {
    return json({ error: 'Send JSON.' }, 400);
  }
  const act = ACTIONS[body.action];
  if (!act) return json({ error: 'Unknown action.' }, 400);
  try {
    const uid = await whoIs(req, env, fetcher);
    return json(await act({ sql, api, uid, body }));
  } catch (e) {
    // Messages raised by the database checks are written for the person too.
    if (e instanceof Say || (e?.severity === 'ERROR' && e?.code === 'P0001')) return json({ error: e.message });
    console.error(body.action + ': ' + (e?.stack || e));
    return json({ error: 'Something went wrong. Try again.' });
  }
}

let db = null;
if (typeof Deno !== 'undefined' && Deno.serve) {
  Deno.serve(async (req) => {
    try {
      db = db || postgres(Deno.env.get('SUPABASE_DB_URL'), { prepare: false, max: 3, idle_timeout: 20 });
      return await handle(req, db);
    } catch (e) {
      console.error(e);
      return json({ error: 'failed' }, 500);
    }
  });
}
