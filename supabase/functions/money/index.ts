// @ts-nocheck
import postgres from 'npm:postgres@3.4.5';

const SITE = 'https://shopdesk.com.ng';
const FLUTTERWAVE = 'https://api.flutterwave.com/v3';
const PAYSTACK = 'https://api.paystack.co';
export const GATEWAYS = ['flutterwave', 'paystack'];
const NAMES = { flutterwave: 'Flutterwave', paystack: 'Paystack' };
const SHIPBUBBLE = 'https://api.shipbubble.com/v1';
const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (o, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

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

const lagosDate = (now = Date.now()) => new Date(now + 3600000).toISOString().slice(0, 10);
const validDate = (s) => (s && !Number.isNaN(Date.parse(s)) ? new Date(s).toISOString() : null);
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

  const flutterwave = (path, body, method) => {
    const key = get('FLW_SECRET_KEY');
    if (!key) throw say('Paying with Flutterwave isn’t set up yet. Pick another way to pay.');
    return call(FLUTTERWAVE, path, key, body, method);
  };
  const paystack = (path, body, method) => {
    const key = get('PAYSTACK_SECRET_KEY');
    if (!key) throw say('Paying with Paystack isn’t set up yet. Pick another way to pay.');
    return call(PAYSTACK, path, key, body, method);
  };
  const modeOf = (g) => {
    if (g === 'paystack')
      return get('PAYSTACK_SECRET_KEY') ? (get('PAYSTACK_SECRET_KEY').startsWith('sk_live_') ? 'live' : 'test') : null;
    if (g === 'flutterwave')
      return get('FLW_SECRET_KEY') ? (/_TEST/i.test(get('FLW_SECRET_KEY')) ? 'test' : 'live') : null;
    return null;
  };
  const ship = (path, body, method) => {
    const key = get('SHIPBUBBLE_API_KEY');
    if (!key) throw say('ShopDesk Delivery isn’t set up yet. Use your own rider for now.');
    return call(SHIPBUBBLE, path, key, body, method);
  };

  return { flutterwave, paystack, ship, get, modeOf, testMode: (g) => modeOf(g) === 'test' };
}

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
  for (const [words, name] of CATEGORY_WORDS)
    if (words.test(sells || '')) {
      const c = find(name);
      if (c) return c.category_id;
    }
  const other = find(/other|general|miscell/i) || find(/fashion|wear/i) || categories[0];
  if (!other) throw say('ShopDesk Delivery can’t get prices right now. Try again shortly.');
  return other.category_id;
}

const LAGOS_AREAS = [
  'abule egba',
  'agege',
  'ajah',
  'alaba',
  'alimosho',
  'amuwo odofin',
  'anthony',
  'apapa',
  'badagry',
  'banana island',
  'berger',
  'dolphin estate',
  'ebute metta',
  'egbeda',
  'ejigbo',
  'epe',
  'festac',
  'gbagada',
  'ibeju-lekki',
  'idimu',
  'ifako',
  'igando',
  'ijaiye',
  'ijora',
  'ikeja',
  'ikeja gra',
  'ikorodu',
  'ikota',
  'ikotun',
  'ikoyi',
  'ilupeju',
  'ipaja',
  'isolo',
  'jakande',
  'ketu',
  'lagos island',
  'lekki phase 1',
  'lekki (chevron, osapa, agungi)',
  'magodo',
  'maryland',
  'mile 2',
  'mushin',
  'obalende',
  'ogba',
  'ogudu',
  'ojo',
  'ojodu',
  'ojota',
  'okota',
  'omole',
  'oniru',
  'opebi',
  'oregun',
  'oshodi',
  'palmgrove',
  'sangotedo',
  'satellite town',
  'shomolu',
  'surulere',
  'victoria island',
  'yaba',
];
const CITY_STATES = {
  abeokuta: 'Ogun',
  abuja: 'FCT',
  akure: 'Ondo',
  asaba: 'Delta',
  awka: 'Anambra',
  'benin city': 'Edo',
  calabar: 'Cross River',
  enugu: 'Enugu',
  ibadan: 'Oyo',
  'ijebu ode': 'Ogun',
  ilorin: 'Kwara',
  jos: 'Plateau',
  kaduna: 'Kaduna',
  kano: 'Kano',
  lokoja: 'Kogi',
  'mowe / ibafo': 'Ogun',
  ogbomosho: 'Oyo',
  onitsha: 'Anambra',
  osogbo: 'Osun',
  'ota / sango': 'Ogun',
  owerri: 'Imo',
  'port harcourt': 'Rivers',
  uyo: 'Akwa Ibom',
  warri: 'Delta',
};
export function fullAddress(address, area) {
  let a = String(address || '')
    .trim()
    .replace(/[,\s]+$/, '');
  const has = (w) => a.toLowerCase().includes(w.toLowerCase());
  const ar = String(area || '').trim();
  const key = ar.toLowerCase();
  if (ar && !has(ar.replace(/\s*\(.*\)$/, ''))) a += ', ' + ar.replace(/\s*\(.*\)$/, '');
  const state = LAGOS_AREAS.includes(key) ? 'Lagos' : CITY_STATES[key];
  if (state && !has(state)) a += ', ' + state + (state === 'FCT' ? '' : ' State');
  if (!has('nigeria')) a += ', Nigeria';
  return a;
}

async function addressCode(api, who) {
  try {
    const { area, ...rest } = who;
    const d = await api.ship('/shipping/address/validate', { ...rest, address: fullAddress(who.address, area) });
    if (!d?.address_code) throw new Error('no address code');
    return d.address_code;
  } catch (e) {
    if (e instanceof Say) throw e;
    console.error('address check (' + fullAddress(who.address, who.area) + '): ' + e.message);
    return null;
  }
}

async function pickupCode(sql, api, shop) {
  if (shop.pickup_code) return shop.pickup_code;
  const code = await addressCode(api, {
    name: shop.name,
    email: shop.email,
    phone: shop.phone || '',
    address: shop.pickup_address,
  });
  if (!code)
    throw say(
      'The courier service couldn’t find your pickup address. On the Shop tab, write it as number, street, area, city and state.',
    );
  await sql`update public.shops set pickup_code = ${code} where id = ${shop.id} and pickup_address = ${shop.pickup_address}`;
  return code;
}

async function shipbubbleQuotes(sql, api, info) {
  const { order, shop, items, margin } = info;
  const from = await pickupCode(sql, api, shop);
  const to = await addressCode(api, {
    name: order.name,
    email: order.email || 'order' + order.id + '@shopdesk.com.ng',
    phone: order.phone,
    address: order.address,
    area: order.area,
    ...(order.lat != null && order.lng != null ? { latitude: Number(order.lat), longitude: Number(order.lng) } : {}),
  });
  if (!to)
    throw say(
      'The courier service couldn’t find the delivery address. Ask the customer for the street, area and city, or use your own rider.',
    );
  let d;
  try {
    d = await api.ship('/shipping/fetch_rates', {
      sender_address_code: from,
      reciever_address_code: to,
      service_type: 'pickup',
      pickup_date: lagosDate(),
      category_id: await categoryFor(api, shop.sells),
      package_items: (items || []).map((i) => ({
        name: String(i.name).slice(0, 80),
        description: String(i.name).slice(0, 120),
        unit_weight: '0.5',
        unit_amount: String(i.price),
        quantity: String(i.qty),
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
    .filter(
      (c) =>
        c.courier_id && c.service_code && Number(c.rate_card_amount || c.total) > 0 && doorToDoor(c) && !blocked(c),
    )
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
  if (fastest)
    for (const q of list)
      q.fastest = q.courier_id === String(fastest.courier_id) && q.service_code === String(fastest.service_code);
  return list;
}

export async function fetchQuotes(sql, api, info) {
  if (!api.get('SHIPBUBBLE_API_KEY')) throw say('ShopDesk Delivery isn’t set up yet. Use your own rider for now.');
  let all;
  try {
    all = await shipbubbleQuotes(sql, api, info);
  } catch (e) {
    if (e instanceof Say) throw e;
    console.error('quotes: ' + (e?.message || e));
    all = [];
  }
  const list = all.sort((a, b) => a.price - b.price).slice(0, 6);
  if (!list.length) throw say('No courier can take this order right now. Try again later or use your own rider.');
  list[0].cheapest = true;
  return list;
}

const NOT_DOOR =
  /drop[\s_-]?off|terminal|\bhub\b|cent(er|re)|station|collection point|pick[\s_-]?up point|walk[\s_-]?in|self[\s_-]?(pick|collect)|office pick/i;
const BLOCKED = /\bfez\b/i;
export const blocked = (c) => BLOCKED.test([c.courier_id, c.courier_name, c.service_code].filter(Boolean).join(' '));

export function doorToDoor(c) {
  if (String(c.service_type || '').toLowerCase() !== 'pickup') return false;
  if (c.dropoff_station || c.pickup_station) return false;
  const words = [c.courier_name, c.service_code, c.service_type, c.delivery_eta, c.pickup_eta, c.info, c.description]
    .filter(Boolean)
    .join(' ');
  return !NOT_DOOR.test(words);
}

async function createLabel(api, q) {
  return api.ship('/shipping/labels', {
    request_token: q.token,
    service_code: q.service_code,
    courier_id: q.courier_id,
  });
}

export async function bookCourier(sql, api, quote, info, budget) {
  const fits = (q) => !!q && Number(q.cost) > 0 && Number(q.cost) <= budget;
  let label;
  try {
    if (!fits(quote)) throw new Error('saved price is over the budget');
    label = await createLabel(api, quote);
  } catch (e) {
    if (e instanceof Say) throw e;
    if (/balance|insufficient|fund/i.test(e.message)) return walletLow(sql, 'Shipbubble', e.message);
    console.error('label (saved prices): ' + e.message);
    const fresh = (await fetchQuotes(sql, api, info)).filter(fits);
    const again =
      fresh.find((q) => q.courier_id === quote.courier_id && q.service_code === quote.service_code) ||
      fresh.sort((a, b) => a.cost - b.cost)[0];
    if (!again) throw say(TOO_DEAR);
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

const TOO_DEAR =
  'Every courier costs more than the delivery paid on this order right now. Try again later, or use your own rider.';

async function walletLow(sql, who, why) {
  console.error('courier wallet (' + who + '): ' + why);
  await sql`select public.notify_admins('courier_wallet', 'Top up the courier wallet', ${'A shop tried to book ShopDesk Delivery but the ' + who + ' wallet is too low.'}, '/admin#money')`.catch(
    () => {},
  );
  throw say(
    'ShopDesk Delivery can’t book right now. We have been told and are fixing it. Use your own rider if it can’t wait.',
  );
}

export function shipmentUpdate(s) {
  const steps = (s.package_status || [])
    .map((x) => ({ status: String(x.status || '').slice(0, 80), at: validDate(x.datetime) }))
    .filter((x) => x.status)
    .slice(-20);
  const r = s.courier?.rider_info;
  const rider =
    r && (r.name || r.phone)
      ? { name: String(r.name || '').slice(0, 60), phone: String(r.phone || '').slice(0, 20) }
      : null;
  return {
    status: String(s.status || '')
      .toLowerCase()
      .slice(0, 40),
    ...(steps.length ? { steps } : {}),
    ...(s.tracking_url ? { tracking_url: s.tracking_url } : {}),
    ...(s.courier?.tracking_code ? { tracking_code: String(s.courier.tracking_code) } : {}),
    ...(rider ? { rider } : {}),
  };
}

const BANKS = {
  OPay: /opay|paycom/i,
  Moniepoint: /moniepoint/i,
  Kuda: /kuda/i,
  PalmPay: /palmpay/i,
  'Access Bank': /^access bank/i,
  Carbon: /carbon/i,
  Citibank: /citi ?bank/i,
  Ecobank: /ecobank/i,
  FairMoney: /fairmoney/i,
  FCMB: /first city monument|fcmb/i,
  'Fidelity Bank': /^fidelity/i,
  'First Bank': /^first bank/i,
  'Globus Bank': /globus/i,
  GTBank: /guaranty trust|gtbank/i,
  'Jaiz Bank': /jaiz/i,
  'Keystone Bank': /keystone/i,
  'Lotus Bank': /lotus/i,
  'Optimus Bank': /optimus/i,
  Paga: /^paga/i,
  'Parallex Bank': /parallex/i,
  'Polaris Bank': /polaris/i,
  'PremiumTrust Bank': /premium ?trust/i,
  'Providus Bank': /providus/i,
  'Signature Bank': /signature/i,
  'Stanbic IBTC': /stanbic/i,
  'Standard Chartered': /standard chartered/i,
  'Sterling Bank': /^sterling/i,
  'SunTrust Bank': /suntrust/i,
  'TAJ Bank': /^taj/i,
  'Titan Trust Bank': /titan/i,
  UBA: /united bank for africa|^uba\b/i,
  'Union Bank': /^union bank/i,
  'Unity Bank': /^unity/i,
  VFD: /vfd/i,
  'Wema Bank': /wema/i,
  'Zenith Bank': /zenith/i,
};
const bankLists = {};
export async function bankCode(api, bank, via = 'flutterwave') {
  const re = BANKS[bank];
  if (!re) return null;
  if (!bankLists[via])
    bankLists[via] =
      via === 'paystack'
        ? (await api.paystack('/bank?country=nigeria&perPage=200')) || []
        : (await api.flutterwave('/banks/NG')) || [];
  const hits = bankLists[via].filter((b) => b.active !== false && (re.test(b.name || '') || re.test(b.slug || '')));
  hits.sort((a, b) => String(a.name).length - String(b.name).length);
  return hits[0]?.code || null;
}

const NUBAN = {
  'Access Bank': '044',
  Citibank: '023',
  Ecobank: '050',
  'Fidelity Bank': '070',
  'First Bank': '011',
  FCMB: '214',
  'Globus Bank': '103',
  GTBank: '058',
  'Jaiz Bank': '301',
  'Keystone Bank': '082',
  'Polaris Bank': '076',
  'Providus Bank': '101',
  'Stanbic IBTC': '221',
  'Standard Chartered': '068',
  'Sterling Bank': '232',
  'SunTrust Bank': '100',
  'TAJ Bank': '302',
  'Titan Trust Bank': '102',
  UBA: '033',
  'Union Bank': '032',
  'Unity Bank': '215',
  'Wema Bank': '035',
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
  'OPay',
  'PalmPay',
  'Moniepoint',
  'Kuda',
  ...Object.keys(NUBAN).filter((b) => nubanOk(NUBAN[b], num)),
];

export const lookupVia = (api) => ['flutterwave', 'paystack'].find((g) => api.modeOf(g) === 'live') || null;

export async function findAccount(api, num, banks, via = lookupVia(api) || 'flutterwave') {
  const found = await Promise.all(
    banks.map(async (b) => {
      try {
        const code = await bankCode(api, b, via);
        if (!code) return null;
        const d =
          via === 'paystack'
            ? await api.paystack('/bank/resolve?account_number=' + num + '&bank_code=' + encodeURIComponent(code))
            : await api.flutterwave('/accounts/resolve', { account_number: num, account_bank: code });
        const name = d && (d.account_name || d.accountName);
        return name ? { bank: b, account_name: String(name).trim().slice(0, 60) } : null;
      } catch (e) {
        return null;
      }
    }),
  );
  return found.filter(Boolean);
}

const checks = new Map();
function allowCheck(uid) {
  const now = Date.now();
  const recent = (checks.get(uid) || []).filter((t) => now - t < 600000);
  if (recent.length >= 20) return false;
  recent.push(now);
  checks.set(uid, recent);
  return true;
}

const NOT_YET = 'This shop can’t take online payments yet. Pay by transfer to the account below.';

export async function ensureSubaccount(sql, api, shop) {
  const want = shop.bank + ':' + shop.account_number;
  if (shop.subaccount && shop.subaccount_for === want) return shop.subaccount;
  const code = await bankCode(api, shop.bank, 'paystack');
  if (!code || !/^\d{10}$/.test(shop.account_number || '')) throw say(NOT_YET);
  const body = {
    business_name: String(shop.name).slice(0, 100),
    settlement_bank: code,
    account_number: shop.account_number,
    percentage_charge: 0,
  };
  let d;
  try {
    d = shop.subaccount
      ? await api.paystack('/subaccount/' + shop.subaccount, body, 'PUT')
      : await api.paystack('/subaccount', body);
  } catch (e) {
    if (e instanceof Say) throw e;
    console.error('paystack subaccount: ' + e.message);
    throw Object.assign(say(NOT_YET), { detail: 'subaccount: ' + String(e.body?.message || e.message).slice(0, 150) });
  }
  const sub = d?.subaccount_code || shop.subaccount;
  await sql`update public.shops set paystack_subaccount = ${sub}, paystack_for = ${want} where id = ${shop.id}`;
  return sub;
}
export async function payoutFor(sql, api, shop, via) {
  const want = shop.bank + ':' + shop.account_number;
  const have = (
    await sql`select code, for_account from public.shop_payouts where shop_id = ${shop.id}::uuid and provider = ${via}`
  )[0];
  if (have && have.for_account === want) return have.code;
  let made;
  try {
    const code = await bankCode(api, shop.bank, via);
    if (!code) throw Object.assign(say(NOT_YET), { detail: NAMES[via] + ' has no bank called ' + shop.bank });
    if (!/^\d{10}$/.test(shop.account_number || '')) throw say(NOT_YET);
    const owner =
      (
        await sql`select u.email, s.whatsapp from public.shops s left join auth.users u on u.id = s.owner_id where s.id = ${shop.id}::uuid`
      )[0] || {};
    const d = await api.flutterwave('/subaccounts', {
      account_bank: code,
      account_number: shop.account_number,
      business_name: String(shop.name).slice(0, 100),
      business_email: owner.email || 'shop@shopdesk.com.ng',
      business_mobile: String(owner.whatsapp || '').replace(/\D/g, '') || '08000000000',
      country: 'NG',
      split_type: 'flat',
      split_value: 0,
    });
    made = d?.subaccount_id;
  } catch (e) {
    if (e instanceof Say) throw e;
    console.error(via + ' payout account: ' + e.message);
    throw Object.assign(say(NOT_YET), {
      detail: 'payout account: ' + String(e.body?.message || e.message).slice(0, 150),
    });
  }
  if (!made) throw say(NOT_YET);
  await sql`insert into public.shop_payouts (shop_id, provider, code, for_account) values (${shop.id}::uuid, ${via}, ${made}, ${want})
    on conflict (shop_id, provider) do update set code = excluded.code, for_account = excluded.for_account, updated_at = now()`;
  return made;
}

const totals = (r) => {
  const fee = Number(r.fee || 0),
    service = Number(r.service || 0),
    debt = Number(r.debt_part || 0);
  return {
    fee,
    service,
    total: r.amount + fee + service,
    shopShare: r.amount - r.delivery_part - debt,
    ours: r.delivery_part + debt + fee + service,
  };
};

const GATE = {
  paystack: {
    async start(sql, api, r, back, ref) {
      const { fee, total, ours, shopShare } = totals(r);
      const sub = api.testMode('paystack') || shopShare <= 0 ? null : await ensureSubaccount(sql, api, r.shop);
      const body = {
        email: r.email,
        amount: total * 100,
        currency: 'NGN',
        reference: ref,
        ...(sub && {
          subaccount: sub,
          bearer: fee > 0 || (r.delivery_part > 0 && r.fee_by === 'shopdesk') ? 'account' : 'subaccount',
        }),
        callback_url: SITE + back,
        ...(r.how === 'bank' && { channels: ['bank_transfer'] }),
        ...(r.how === 'card' && { channels: ['card'] }),
        metadata: { order_id: r.order_id, shop: r.shop.slug, cancel_action: SITE + back },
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
  flutterwave: {
    async start(sql, api, r, back, ref) {
      const { total, shopShare } = totals(r);
      const sub =
        api.testMode('flutterwave') || shopShare <= 0 ? null : await payoutFor(sql, api, r.shop, 'flutterwave');
      const d = await api.flutterwave('/payments', {
        tx_ref: ref,
        amount: total,
        currency: 'NGN',
        redirect_url: SITE + back,
        customer: { email: r.email },
        customizations: { title: r.shop.name },
        ...(r.how && { payment_options: r.how === 'bank' ? 'banktransfer' : 'card' }),
        meta: { order_id: r.order_id, shop: r.shop.slug },
        ...(sub && {
          subaccounts: [{ id: sub, transaction_charge_type: 'flat_subaccount', transaction_charge: shopShare }],
        }),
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
      await api.flutterwave('/transactions/' + encodeURIComponent(p.gateway_id) + '/refund', {
        amount: p.refund_amount,
      });
    },
  },
};

export async function startPayment(sql, api, r, back, ref, via = 'flutterwave') {
  const g = GATE[via];
  if (!g) throw say('Pick a way to pay.');
  await sql`update public.online_payments set provider = ${via} where reference = ${ref}`;
  try {
    const s = await g.start(sql, api, r, back, ref);
    await sql`update public.online_payments set split = ${!!s.split} where reference = ${ref}`;
    return { url: s.url, reference: ref };
  } catch (e) {
    const why = String(e.detail || e.body?.message || e.message || e).slice(0, 200);
    console.error(via + ' start: ' + why);
    await sql`insert into public.audit_log (actor, action, shop_id, detail) values (null, 'pay_start_failed', ${r.shop.id}::uuid,
      ${NAMES[via] + ' could not start a payment for order #' + r.order_id + ': ' + why})`.catch(() => {});
    if (e instanceof Say) throw e;
    throw say(`Paying with ${NAMES[via]} isn’t working right now. Try another way to pay.`);
  }
}

async function startFirst(sql, api, r, back, ref, ways, how) {
  const run = { ...r, how: how === 'bank' || how === 'card' ? how : null };
  for (let i = 0; i < ways.length; i++) {
    try {
      return await startPayment(sql, api, run, back, ref, ways[i]);
    } catch (e) {
      if (!(e instanceof Say) || i === ways.length - 1)
        throw ways.length > 1 && e instanceof Say
          ? say('Paying online isn’t working right now. Pay straight to the shop, or try again in a few minutes.')
          : e;
    }
  }
  throw say('Paying online isn’t on yet. Pay by transfer for now.');
}

export async function confirmPayment(sql, api, ref) {
  const via =
    (await sql`select provider from public.online_payments where reference = ${ref}`)[0]?.provider || 'flutterwave';
  let v;
  try {
    if (!GATE[via]) return { paid: false, status: 'unknown' };
    v = await GATE[via].verify(api, ref);
  } catch (e) {
    if (e instanceof Say) throw e;
    if (e.http === 404 || e.http === 400) return { paid: false, status: 'unknown' };
    throw say('Couldn’t check the payment yet. Refresh in a moment.');
  }
  if (!v.kobo) return { paid: false, status: v.status || 'unknown' };
  if (v.id)
    await sql`update public.online_payments set gateway_id = ${v.id} where reference = ${ref} and gateway_id is null`;
  const r = (await sql`select public.money_paid(${ref}, ${v.kobo}::bigint) as r`)[0].r;
  if (r.refund > 0) await refund(sql, api, ref);
  if (r.short) return { paid: false, status: 'short' };
  return { paid: true, order_id: r.order_id };
}

export async function confirmDebtPayment(sql, api, ref) {
  const p = (await sql`select provider, status from public.debt_payments where reference = ${ref}`)[0];
  if (!p) return { paid: false, status: 'unknown' };
  if (p.status === 'paid') return { paid: true };
  let v;
  try {
    if (!GATE[p.provider || 'flutterwave']) return { paid: false, status: 'unknown' };
    v = await GATE[p.provider || 'flutterwave'].verify(api, ref);
  } catch (e) {
    if (e instanceof Say) throw e;
    if (e.http === 404 || e.http === 400) return { paid: false, status: 'unknown' };
    throw say('Couldn’t check the payment yet. Refresh in a moment.');
  }
  if (!v.kobo) return { paid: false, status: v.status || 'unknown' };
  if (v.id)
    await sql`update public.debt_payments set gateway_id = ${v.id} where reference = ${ref} and gateway_id is null`;
  const r = (await sql`select public.money_debt_paid(${ref}, ${v.kobo}::bigint) as r`)[0].r;
  return { paid: true, left: r.left };
}
const isDebtRef = (ref) => /^SDDEBT-[A-Z0-9-]{6,34}$/.test(ref);

export async function refund(sql, api, ref) {
  const p = (await sql`select * from public.online_payments where reference = ${ref}`)[0];
  if (!p || p.refund_status !== 'due' || !(p.refund_amount > 0)) return;
  let ok = true,
    note = '';
  try {
    if (!GATE[p.provider]) throw new Error(p.provider + ' is no longer used');
    await GATE[p.provider].refund(api, p);
  } catch (e) {
    ok = false;
    note = String(e.body?.message || e.message || 'refund failed').slice(0, 180);
    console.error('refund ' + ref + ': ' + note);
  }
  await sql`select public.money_refund_result(${ref}, ${ok}, ${note || null})`;
}

export async function sendRefunds(sql, api, limit = 10) {
  const rows = await sql`update public.refunds r set status = 'sending'
    where r.id in (select id from public.refunds where status = 'due' order by id limit ${limit} for update skip locked)
    returning r.id, r.amount, r.reason, r.payment_ref`;
  let sent = 0;
  for (const r of rows) {
    const p = (await sql`select * from public.online_payments where reference = ${r.payment_ref}`)[0];
    let ok = true,
      note = '';
    try {
      if (!p || !GATE[p.provider]) throw new Error('payment not found');
      await GATE[p.provider].refund(api, {
        ...p,
        refund_amount: r.amount,
        refund_ref: 'RF' + r.id + '-' + p.reference,
        refund_reason: r.reason || 'Refund',
      });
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

const nameKey = (t) =>
  String(t || '')
    .toUpperCase()
    .replace(/[^A-Z]+/g, ' ')
    .trim()
    .split(/\s+/)
    .filter(Boolean)
    .sort()
    .join(' ');
export const sameNames = (a, b) => !!nameKey(a) && nameKey(a) === nameKey(b);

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

async function whoIs(req, env, fetcher) {
  const auth = req.headers.get('authorization') || '';
  const tok = auth.replace(/^Bearer\s+/i, '');
  const anon = env('SUPABASE_ANON_KEY');
  if (!tok || tok === anon) return null;
  let r;
  try {
    r = await fetcher(env('SUPABASE_URL') + '/auth/v1/user', {
      headers: { Authorization: 'Bearer ' + tok, apikey: anon },
    });
  } catch (e) {
    throw say('The connection dropped. Try again.');
  }
  if (r.status === 401 || r.status === 403)
    throw Object.assign(say('Your sign-in has ended. Sign in again to carry on.'), { signin: true });
  if (!r.ok) throw say('The connection dropped. Try again.');
  return (await r.json()).id || null;
}

const asUser = (sql, uid, fn) =>
  sql.begin(async (tx) => {
    await tx`select set_config('request.jwt.claim.sub', ${uid || ''}, true)`;
    return fn(tx);
  });
const one = async (q) => (await q)[0]?.r;

async function gatewayFor(sql, api, asked, where, missing = 'Order not found.') {
  const via = GATEWAYS.includes(asked) ? asked : 'flutterwave';
  const t = (
    await sql`select s.pay_test, st.pay_gateways from public.orders o join public.shops s on s.id = o.shop_id
    cross join public.settings st where ${where} and st.id = 1`
  )[0];
  if (!t) throw say(missing);
  if (!t.pay_test && !(t.pay_gateways || ['flutterwave']).includes(via))
    throw say(`Paying with ${NAMES[via]} isn’t on. Pick another way to pay.`);
  if (api.testMode(via) && !t.pay_test) throw say('Paying online isn’t on yet. Pay by transfer for now.');
  return via;
}

async function gatewaysFor(sql, api, where, missing) {
  const t = (
    await sql`select s.pay_test, st.pay_gateways from public.orders o join public.shops s on s.id = o.shop_id
    cross join public.settings st where ${where} and st.id = 1`
  )[0];
  if (!t) throw say(missing);
  const picked = GATEWAYS.filter((g) => (t.pay_gateways || ['flutterwave']).includes(g));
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
    const q = await asUser(sql, uid, (tx) =>
      one(
        tx`select public.money_pick_quote(${Number(body.order)}, ${String(body.courier_id)}, ${String(body.service_code)}) as r`,
      ),
    );
    return { name: q.name, price: q.price, eta: q.eta, eta_text: q.eta_text };
  },

  async options({ sql, api, uid, body }) {
    if (!uid) throw say('Sign in again.');
    const id = Number(body.order);
    const { info, budget } = await asUser(sql, uid, (tx) => one(tx`select public.money_book_info(${id}) as r`));
    const list = (await fetchQuotes(sql, api, info)).filter((q) => q.cost <= budget);
    if (!list.length) throw say(TOO_DEAR);
    return { list: list.map(({ token, cost, ...q }) => q) };
  },

  async book({ sql, api, uid, body }) {
    if (!uid) throw say('Sign in again.');
    const id = Number(body.order);
    let { quote, info, budget } = await asUser(sql, uid, (tx) => one(tx`select public.money_book_info(${id}) as r`));
    if (body.courier_id && body.service_code) {
      const fresh = await fetchQuotes(sql, api, info);
      quote = fresh.find(
        (q) => q.courier_id === String(body.courier_id) && q.service_code === String(body.service_code),
      );
      if (!quote) throw say('That courier can’t take it now. See the couriers again and pick another.');
      if (quote.cost > budget) throw say('That courier costs more than the delivery paid on this order. Pick another.');
    }
    const s = await bookCourier(sql, api, quote, info, Number(budget) || 0);
    await asUser(sql, uid, (tx) => tx`select public.money_save_shipment(${id}, ${sql.json(s)})`);
    return { courier: s.courier, tracking_url: s.tracking_url, status: s.status };
  },

  async track({ sql, api, uid, body }) {
    let row;
    if (body.token) {
      row = (
        await sql`select sh.sb_order, sh.provider, sh.updated_at from public.shipments sh join public.orders o on o.id = sh.order_id where o.public_token = ${String(body.token)}::uuid`
      )[0];
    } else {
      if (!uid) throw say('Sign in again.');
      const id = await asUser(sql, uid, (tx) => one(tx`select (public.owned_order(${Number(body.order)})).id as r`));
      row = (await sql`select sb_order, provider, updated_at from public.shipments where order_id = ${id}`)[0];
    }
    if (!row) return { shipment: null };
    if (Date.now() - new Date(row.updated_at).getTime() > 60000) {
      try {
        if (row.provider === 'shipbubble') {
          const d = await api.ship('/shipping/labels/list/' + encodeURIComponent(row.sb_order));
          const s = (d?.results || [])[0];
          if (s) await sql`select public.money_ship_update(${row.sb_order}, ${sql.json(shipmentUpdate(s))})`;
        }
      } catch (e) {
        console.error('track: ' + e.message);
      }
    }
    const sh = (
      await sql`select courier, status, steps, rider from public.shipments where sb_order = ${row.sb_order}`
    )[0];
    return { shipment: sh || null };
  },

  async pay({ sql, api, uid, body }) {
    const token = String(body.token || '');
    if (!/^[0-9a-f-]{36}$/i.test(token)) throw say('Order not found.');
    const where = sql`o.public_token = ${token}::uuid`;
    const ways = body.via
      ? [await gatewayFor(sql, api, body.via, where)]
      : await gatewaysFor(sql, api, where, 'Order not found.');
    if (await paidAlready(sql, api, where)) return { paid: true };
    const ref = 'SD' + Date.now().toString(36).toUpperCase() + '-' + crypto.randomUUID().slice(0, 8).toUpperCase();
    const r = await asUser(sql, uid, (tx) => one(tx`select public.money_start_payment(${token}::uuid, ${ref}) as r`));
    return startFirst(sql, api, r, '/o/' + token, ref, ways, body.how);
  },

  async paylink({ sql, api, uid, body }) {
    const pay = String(body.pay || '');
    if (!/^[0-9a-f-]{36}$/i.test(pay)) throw say('This pay link isn’t right. Ask for a new one.');
    const where = sql`o.pay_token = ${pay}::uuid`;
    const bad = 'This pay link isn’t right. Ask for a new one.';
    const ways = body.via
      ? [await gatewayFor(sql, api, body.via, where, bad)]
      : await gatewaysFor(sql, api, where, bad);
    if (await paidAlready(sql, api, where)) return { paid: true };
    const ref = 'SD' + Date.now().toString(36).toUpperCase() + '-' + crypto.randomUUID().slice(0, 8).toUpperCase();
    const r = (await sql`select public.money_start_link_payment(${pay}::uuid, ${ref}, ${uid || null}::uuid) as r`)[0].r;
    return startFirst(sql, api, r, '/pay/' + pay, ref, ways, body.how);
  },

  async paydebt({ sql, api, uid, body }) {
    if (!uid) throw say('Sign in again.');
    const t = (
      await sql`select s.pay_test, st.pay_gateways from public.shops s cross join public.settings st where s.owner_id = ${uid}::uuid and st.id = 1`
    )[0];
    if (!t) throw say('Shop not found.');
    const picked = GATEWAYS.filter((g) => (t.pay_gateways || ['flutterwave']).includes(g));
    const ways = picked.filter((g) => api.modeOf(g) && (!api.testMode(g) || t.pay_test));
    if (!ways.length) throw say('Paying online isn’t on yet. Message ShopDesk to pay by transfer.');
    const ref = 'SDDEBT-' + Date.now().toString(36).toUpperCase() + '-' + crypto.randomUUID().slice(0, 8).toUpperCase();
    const d = await asUser(sql, uid, (tx) => one(tx`select public.money_start_debt_payment(${ref}) as r`));
    const r = {
      amount: d.amount,
      delivery_part: d.amount,
      debt_part: 0,
      fee: 0,
      service: 0,
      email: d.email,
      shop: d.shop,
      order_id: 'debt',
      how: body.how || null,
    };
    for (let i = 0; i < ways.length; i++) {
      try {
        await sql`update public.debt_payments set provider = ${ways[i]} where reference = ${ref}`;
        const st = await GATE[ways[i]].start(sql, api, r, '/?debt=' + ref, ref);
        return { url: st.url, reference: ref };
      } catch (e) {
        console.error(ways[i] + ' debt start: ' + String(e.detail || e.body?.message || e.message || e).slice(0, 200));
        if (i === ways.length - 1) throw say('Paying online isn’t working right now. Try again in a few minutes.');
      }
    }
  },

  async check({ sql, api, body }) {
    const ref = String(body.reference || '');
    if (isDebtRef(ref)) return confirmDebtPayment(sql, api, ref);
    if (!/^SD[A-Z0-9-]{6,40}$/.test(ref)) return { paid: false, status: 'unknown' };
    const known = (await sql`select status from public.online_payments where reference = ${ref}`)[0];
    if (!known) return { paid: false, status: 'unknown' };
    if (known.status === 'paid') return { paid: true };
    return confirmPayment(sql, api, ref);
  },

  async refunds({ sql, api }) {
    return sendRefunds(sql, api);
  },

  async bankcheck({ sql, api, uid }) {
    const admin = uid && (await asUser(sql, uid, (tx) => one(tx`select public.is_admin() as r`)));
    if (!admin) throw say('Not allowed.');
    if (!lookupVia(api)) throw say('Add a live Flutterwave or Paystack key first.');
    const shops = await sql`select id, name, slug, status, bank, account_number, account_name, id_name from public.shops
      where status in ('active', 'pending') and account_number ~ '^[0-9]{10}$' and bank <> 'Other bank' order by name`;
    const out = [];
    for (let i = 0; i < shops.length; i += 4) {
      const part = await Promise.all(
        shops.slice(i, i + 4).map(async (s) => {
          const found = (await findAccount(api, s.account_number, [s.bank]))[0];
          const bankName = found ? found.account_name : null;
          return {
            id: s.id,
            name: s.name,
            slug: s.slug,
            status: s.status,
            bank: s.bank,
            account: '••••' + s.account_number.slice(-4),
            saved: s.account_name,
            bank_name: bankName,
            id_name: s.id_name,
            ok: !!bankName && sameNames(bankName, s.account_name) && (!s.id_name || sameNames(bankName, s.id_name)),
          };
        }),
      );
      out.push(...part);
    }
    return { shops: out };
  },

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
    const sk = api.get('SHIPBUBBLE_API_KEY');
    const out = {
      flutterwave: { set: !!api.modeOf('flutterwave'), mode: api.modeOf('flutterwave') },
      paystack: { set: !!api.modeOf('paystack'), mode: api.modeOf('paystack') },
      courier: { set: !!sk, mode: sk ? (sk.startsWith('sb_prod_') ? 'live' : 'test') : null, balance: null },
    };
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
  if (!key || !same(hex(await hmac512(key, raw)), req.headers.get('x-paystack-signature') || ''))
    return json({ error: 'bad signature' }, 401);
  let ev;
  try {
    ev = JSON.parse(raw);
  } catch (e) {
    return json({ ok: true });
  }
  const ref = ev?.data?.reference;
  if (ev?.event === 'charge.success' && typeof ref === 'string' && /^SD[A-Z0-9-]{6,40}$/.test(ref)) {
    const known = isDebtRef(ref)
      ? null
      : (await sql`select provider, status from public.online_payments where reference = ${ref}`)[0];
    if (isDebtRef(ref) || (known && known.provider === 'paystack' && known.status !== 'paid')) {
      try {
        await (isDebtRef(ref) ? confirmDebtPayment(sql, api, ref) : confirmPayment(sql, api, ref));
      } catch (e) {
        console.error('paystack hook ' + ref + ': ' + e.message);
        return json({ error: 'try again' }, 503);
      }
    }
  }
  return json({ ok: true });
}

async function gatewayHook(req, sql, api, via) {
  const raw = await req.text();
  if (
    via === 'flutterwave' &&
    api.get('FLW_WEBHOOK_HASH') &&
    !same(req.headers.get('verif-hash') || '', api.get('FLW_WEBHOOK_HASH'))
  ) {
    return json({ error: 'bad signature' }, 401);
  }
  let ev;
  try {
    ev = JSON.parse(raw);
  } catch (e) {
    return json({ ok: true });
  }
  const ref = ev?.data?.tx_ref || ev?.txRef;
  if (typeof ref === 'string' && isDebtRef(ref)) {
    const known = (await sql`select provider, status from public.debt_payments where reference = ${ref}`)[0];
    if (known && known.provider === via && known.status !== 'paid') {
      try {
        await confirmDebtPayment(sql, api, ref);
      } catch (e) {
        console.error(via + ' hook ' + ref + ': ' + e.message);
        return json({ error: 'try again' }, 503);
      }
    }
  } else if (typeof ref === 'string' && /^SD[A-Z0-9-]{6,40}$/.test(ref)) {
    const known = (await sql`select provider, status from public.online_payments where reference = ${ref}`)[0];
    if (known && known.provider === via && known.status !== 'paid') {
      try {
        await confirmPayment(sql, api, ref);
      } catch (e) {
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

export async function handle(req, sql, opts = {}) {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'Use POST.' }, 405);
  const env = opts.env || ((k) => Deno.env.get(k));
  const fetcher = opts.fetch || fetch;
  const api = makeApi(env, fetcher);
  const hook = new URL(req.url).searchParams.get('hook');
  if (hook === 'shipbubble') return shipbubbleHook(req, sql, api);
  if (hook === 'flutterwave') return gatewayHook(req, sql, api, hook);
  if (hook === 'paystack') return paystackHook(req, sql, api);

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
    if (e instanceof Say || (e?.severity === 'ERROR' && e?.code === 'P0001'))
      return json({ error: e.message, ...(e.signin && { signin: true }) });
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
