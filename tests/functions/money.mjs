// The money server function, run with Node against the test database that tests/db/run.sh leaves behind,
// with Paystack, Shipbubble and Supabase sign-in faked. Run tests/db/run.sh first, then: node tests/functions/money.mjs
// Uses the usual PGHOST, PGPORT, PGUSER and PGPASSWORD; TEST_DB names the database (shopdesk_test).
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath, pathToFileURL } from 'node:url';
import postgres from 'postgres';

const here = path.dirname(fileURLToPath(import.meta.url));
const copy = path.join(os.tmpdir(), 'shopdesk-money-' + process.pid + '.mjs');
fs.writeFileSync(copy, fs.readFileSync(path.join(here, '../../supabase/functions/money/index.ts'), 'utf8')
  .replace("'npm:postgres@3.4.5'", JSON.stringify(import.meta.resolve('postgres'))));
const { handle, bankCode, nubanOk, likelyBanks, stateIn, fezStatus } = await import(pathToFileURL(copy).href);
fs.unlinkSync(copy);

const sql = postgres({ database: process.env.TEST_DB || 'shopdesk_test', max: 3, onnotice: () => {} });
const SHOP = 'c7700000-0000-4000-8000-000000000001', CUST = 'c7700000-0000-4000-8000-000000000002', ADMIN = 'c7700000-0000-4000-8000-000000000009';
const ENV = { PAYSTACK_SECRET_KEY: 'sk_test_abc', SHIPBUBBLE_API_KEY: 'sb_sandbox_xyz', SUPABASE_URL: 'https://x.supabase.co', SUPABASE_ANON_KEY: 'anon' };
const calls = [];
const reply = (data, status = 200, extra = {}) => new Response(JSON.stringify({ status: status < 300 ? 'success' : 'failed', data, ...extra }), { status });
let labelFails = 0;
let labelId = 'SB-777';
let sbNoRates = false; // the fake Shipbubble has no courier for the order // the Shipbubble order number the fake gives a new label
async function fakeFetch(url, init = {}) {
  const body = init.body ? JSON.parse(init.body) : null;
  calls.push({ url, method: init.method || 'GET', body, headers: init.headers });
  const u = new URL(url);
  if (u.pathname === '/auth/v1/user') {
    const t = (init.headers.Authorization || '').slice(7);
    return new Response(JSON.stringify({ id: { shop: SHOP, cust: CUST, admin: ADMIN }[t] }), { status: t in { shop: 1, cust: 1, admin: 1 } ? 200 : 401 });
  }
  if (u.host === 'api.shipbubble.com') {
    if (u.pathname.endsWith('/address/validate')) return reply({ address_code: body.address.includes('Herbert') ? 111 : 222 });
    if (u.pathname.endsWith('/labels/categories')) return reply([{ category_id: 98246239, category: 'Fashion wears' }, { category_id: 90097994, category: 'Accessories' }]);
    if (u.pathname.endsWith('/fetch_rates') && sbNoRates) return reply({ request_token: 'RT' + calls.length, couriers: [] });
    if (u.pathname.endsWith('/fetch_rates')) return reply({ request_token: 'RT' + calls.length, couriers: [
      { courier_id: 'gig', courier_name: 'GIG Logistics', service_code: 'gig_std', rate_card_amount: 3120, total: 3000, delivery_eta: 'Within 2 days', delivery_eta_time: '2030-01-03T12:00:00Z' },
      { courier_id: 'kwik', courier_name: 'Kwik', service_code: 'kwik_bike', rate_card_amount: 2010, total: 1900, delivery_eta: 'Same day', delivery_eta_time: 'soon' },
      { courier_id: 'gig', courier_name: 'GIG Logistics', service_code: 'gig_terminal', rate_card_amount: 1500, total: 1400, delivery_eta: 'Collect at GIG centre in 2 days' },
      { courier_id: 'abc', courier_name: 'ABC Cargo', service_code: 'abc_dropoff', service_type: 'dropoff', rate_card_amount: 1200, total: 1100, delivery_eta: '3 days' },
    ], fastest_courier: { courier_id: 'kwik', service_code: 'kwik_bike' } });
    if (u.pathname.endsWith('/shipping/labels')) {
      if (labelFails-- > 0) return reply(null, 400, { message: 'request token expired' });
      return reply({ order_id: labelId, courier: { name: 'Kwik', phone: '08011112222' }, status: 'pending', tracking_url: 'https://track.example/777', payment: { shipping_fee: 1900 } });
    }
    if (u.pathname.includes('/labels/list/')) return reply({ results: [{ order_id: 'SB-777', status: 'in_transit', tracking_url: 'https://track.example/777',
      courier: { tracking_code: 'KW123', rider_info: { name: 'Musa', phone: '08099998888' } }, package_status: [{ status: 'Picked up', datetime: '2030-01-02T10:00:00Z' }] }] });
    if (u.pathname.endsWith('/wallet/balance')) return reply({ balance: 25000.5, currency: 'NGN' });
  }
  if (u.host === 'api.paystack.co') {
    if (u.pathname === '/bank') return new Response(JSON.stringify({ status: true, data: [{ name: 'Kuda Bank', code: '50211' }, { name: 'OPay Digital Services Limited (OPay)', slug: 'paycom', code: '999992' },
      { name: 'Access Bank (Diamond)', code: '063' }, { name: 'Access Bank', code: '044' }, { name: 'Guaranty Trust Bank', code: '058' },
      { name: 'First Bank of Nigeria', code: '011' }, { name: 'United Bank For Africa', code: '033' }] }));
    if (u.pathname === '/bank/resolve') {
      const known = { '2012345678:50211': 'ADA OKAFOR', '8031234567:999992': 'ADA OKAFOR' };
      const name = known[u.searchParams.get('account_number') + ':' + u.searchParams.get('bank_code')];
      return name ? new Response(JSON.stringify({ status: true, data: { account_name: name } })) : new Response(JSON.stringify({ status: false, message: 'Could not resolve account name' }), { status: 422 });
    }
    if (u.pathname === '/subaccount') return new Response(JSON.stringify({ status: true, data: { subaccount_code: 'ACCT_shop1' } }));
    if (u.pathname === '/transaction/initialize' && gw.paystackDown) return new Response('{"status":false,"message":"Service unavailable"}', { status: 503 });
    if (u.pathname === '/transaction/initialize') return new Response(JSON.stringify({ status: true, data: { authorization_url: 'https://checkout.paystack.com/abc' } }));
    if (u.pathname.startsWith('/transaction/verify/')) return new Response(JSON.stringify({ status: true, data: { status: 'success', amount: paidKobo, currency: 'NGN' } }));
  }
  if (u.host === 'api.monnify.com' || u.host === 'sandbox.monnify.com') {
    const ok = (b) => new Response(JSON.stringify({ requestSuccessful: true, responseMessage: 'success', responseCode: '0', responseBody: b }));
    if (u.pathname === '/api/v1/auth/login') return ok({ accessToken: 'mn-token', expiresIn: 3000 });
    if (u.pathname === '/api/v1/banks') return ok([{ name: 'Opay', code: '999992' }, { name: 'Kuda Microfinance Bank', code: '50211' }]);
    if (u.pathname === '/api/v1/sub-accounts') return ok([{ subAccountCode: 'MFY_SUB_1' }]);
    if (u.pathname === '/api/v1/merchant/transactions/init-transaction') return ok({ checkoutUrl: 'https://sandbox.sdk.monnify.com/checkout/xyz' });
    if (u.pathname === '/api/v2/merchant/transactions/query') return ok({ paymentStatus: gw.monnify ? 'PAID' : 'PENDING', amountPaid: gw.monnify || 0, currencyCode: 'NGN' });
  }
  if (u.host === 'api.fezdelivery.co') {
    if (init.headers?.['secret-key'] !== 'fz-live-key') return new Response('{"status":"Error","description":"Organization Secret Key is Required"}', { status: 401 });
    if (u.pathname === '/v1/order/cost') return new Response(JSON.stringify({ status: 'Success', totalCost: 3100 }));
  }
  if (u.host === 'apisandbox.fezdelivery.co') {
    const ok = (o) => new Response(JSON.stringify({ status: 'Success', description: 'ok', ...o }));
    if (u.pathname === '/v1/user/authenticate') return ok({ authDetails: { authToken: 'fz-token', expireToken: '2099-01-01 00:00:00' }, orgDetails: { 'secret-key': 'fz-secret' } });
    if (init.headers?.Authorization !== 'Bearer fz-token' || init.headers?.['secret-key'] !== 'fz-secret') return new Response('{"status":"Error","description":"Organization Secret Key is Required"}', { status: 401 });
    if (u.pathname === '/v1/order/cost') return ok({ cost: { state: body.state, cost: 2000 }, vat: { vatAmount: 150, vatPercent: 7.5 }, surcharge: { hasSurcharge: true, totalAmount: 200 }, totalCost: 2350 });
    if (u.pathname === '/v1/order' && init.method === 'POST') return new Response(JSON.stringify({ status: 'Success', description: 'Order Successfully Created', orderNos: { [body[0].uniqueID]: 'FZ12345678' } }), { status: 201 });
    if (u.pathname === '/v1/order/track/FZ12345678') return ok({ order: { orderNo: 'FZ12345678', orderStatus: fz.status },
      history: [{ orderStatus: 'Picked-Up', statusCreationDate: '2030-01-02 10:00:00', statusDescription: 'Picked up from the shop' },
        { orderStatus: 'Pending Pick-Up', statusCreationDate: '2030-01-02 08:00:00', statusDescription: 'Order created' }] });
    if (u.pathname === '/v1/webhooks/store') return ok({ data: { webhook: body.webhook } });
    if (u.pathname === '/v1/order' && init.method === 'DELETE') return ok({});
  }
  if (u.host === 'api.flutterwave.com') {
    if (u.pathname === '/v3/banks/NG') return reply([{ code: '999992', name: 'OPay' }, { code: '50211', name: 'Kuda Bank' }]);
    if (u.pathname === '/v3/subaccounts') return reply({ id: 9530, subaccount_id: 'RS_1' });
    if (u.pathname === '/v3/accounts/resolve') return body.account_number === '2012345678' && body.account_bank === '50211'
      ? reply({ account_number: body.account_number, account_name: 'ADA OKAFOR' }) : reply(null, 400, { message: 'Sorry, that account number is invalid' });
    if (u.pathname === '/v3/payments') return reply({ link: 'https://checkout.flutterwave.com/v3/hosted/pay/abc' });
    if (u.pathname === '/v3/transactions/verify_by_reference') return reply({ id: 'FLW' + u.searchParams.get('tx_ref'), status: gw.flutterwave ? 'successful' : 'pending', amount: gw.flutterwave || 0, currency: 'NGN' });
    if (/^\/v3\/transactions\/[^/]+\/refund$/.test(u.pathname)) return gw.refundFail ? reply(null, 400, { message: 'Insufficient balance' }) : reply({ status: 'completed', amount_refunded: body.amount });
  }
  return new Response('{}', { status: 404 });
}
const fz = { status: 'Picked-Up' }; // what the fake Fez says about the order
const gw = { monnify: 0, flutterwave: 0 }; // what the fake Monnify and Flutterwave say was paid (₦), 0: not paid
let paidKobo = 0;
const env = (k) => ENV[k];
const post = async (body, who, hook, headers = {}) => {
  const raw = typeof body === 'string' ? body : JSON.stringify(body);
  const req = new Request('https://x.supabase.co/functions/v1/money' + (hook ? '?hook=' + hook : ''), {
    method: 'POST', body: raw, headers: { 'Content-Type': 'application/json', ...(who ? { Authorization: 'Bearer ' + who } : {}), ...headers },
  });
  const r = await handle(req, sql, { env, fetch: fakeFetch });
  return { status: r.status, ...(await r.json()) };
};
let fails = 0;
const check = (name, ok, got) => { console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok ? '' : '  got: ' + JSON.stringify(got))); if (!ok) fails++; };

// set up a shop, an order, and switch both on
await sql`insert into auth.users values (${SHOP}, 'edge-shop@example.com'), (${CUST}, 'edge-cust@example.com'), (${ADMIN}, 'edge-admin@example.com') on conflict do nothing`;
await sql`insert into admins values (${ADMIN}) on conflict do nothing`;
await sql`delete from shops where slug = 'edgeshop'`;
const [shop] = await sql`insert into shops (owner_id, name, slug, bank, account_number, account_name, whatsapp, sells, location, status, pickup_address)
  values (${SHOP}, 'Edge Shoes', 'edgeshop', 'OPay', '0123456780', 'EDGE SHOES', '08031112222', 'Shoes and bags', 'Yaba', 'active', '5 Herbert Macaulay Way, Yaba, Lagos') returning id`;
const [prod] = await sql`insert into products (shop_id, name, price, stock, photo_path) values (${shop.id}, 'Sneakers', 15000, 5, 'x/s.jpg') returning id`;
const tok = await sql.begin(async (tx) => {
  await tx`select set_config('request.jwt.claim.sub', ${CUST}, true)`;
  await tx`set local role authenticated`;
  return (await tx`select place_order('edgeshop', ${sql.json({ name: 'Bola', phone: '08035556666', mode: 'delivery', address: '3 Admiralty Way, Lekki Phase 1', area: 'Lekki' })},
    ${sql.json([{ product_id: prod.id, qty: 1 }])})->>'token' as t`)[0].t;
});
const [ord] = await sql`select id from orders where public_token = ${tok}`;
await sql.begin(async (tx) => { await tx`select set_config('request.jwt.claim.sub', ${ADMIN}, true)`; await tx`select admin_save_settings('{"online_pay_on":true,"delivery_on":true,"delivery_margin":200}')`; });

let r = await post({ action: 'quote', order: ord.id }, 'cust');
check('a customer cannot get courier prices', /not found/i.test(r.error || ''), r);
r = await post({ action: 'quote', order: ord.id }, 'shop');
check('only door-to-door couriers are offered (no centre pickup, no drop-off at the courier)', !r.list?.some((q) => q.service_code === 'gig_terminal' || q.courier_id === 'abc'), r.list);
check('the shop gets prices, cheapest first, margin added, rounded', r.list?.length === 2 && r.list[0].courier_id === 'kwik' && r.list[0].price === 2250 && r.list[1].price === 3350 && r.list[0].cheapest && r.list[0].fastest, r);
check('what ShopDesk pays and the booking token stay on the server', !('cost' in r.list[0]) && !('token' in r.list[0]), r.list?.[0]);
check('a bad eta is dropped', r.list?.[0].eta === null && r.list?.[1].eta === '2030-01-03T12:00:00.000Z', r.list);
const [{ pickup_code }] = await sql`select pickup_code from shops where id = ${shop.id}`;
check('the pickup address code is kept', Number(pickup_code) === 111, pickup_code);
const rates = calls.find((c) => c.url.endsWith('/fetch_rates'));
check('the rates request names the category and the parcel', rates.body.category_id === 98246239 && rates.body.reciever_address_code === 222 && rates.body.package_items[0].quantity === '1', rates.body);
const validated = calls.filter((c) => c.url.endsWith('/address/validate')).map((c) => c.body.address);
check('the area is not added twice', validated.includes('3 Admiralty Way, Lekki Phase 1'), validated);

r = await post({ action: 'pick', order: ord.id, courier_id: 'kwik', service_code: 'kwik_bike' }, 'shop');
check('picking sets the fee', r.price === 2250, r);

r = await post({ action: 'pay', token: tok }, 'cust');
check('with a test key, only a test shop can be paid online', /isn.t on yet/.test(r.error || ''), r);
await sql.begin(async (tx) => { await tx`select set_config('request.jwt.claim.sub', ${ADMIN}, true)`; await tx`select admin_set_pay_test(${shop.id}, true)`; });
r = await post({ action: 'pay', token: tok }, 'shop');
check('only the customer can pay', /Sign in with the account/.test(r.error || ''), r);
r = await post({ action: 'pay', token: tok }, 'cust');
const testInit = calls.filter((c) => c.url.endsWith('/transaction/initialize')).pop()?.body;
check('with a test key, the whole payment goes to ShopDesk (no split)', r.url && testInit.amount === 1773200 && !testInit.subaccount && !testInit.transaction_charge && !calls.some((c) => c.url.includes('/subaccount')), testInit);
const payTok = (await sql`select pay_token from orders where public_token = ${tok}::uuid`)[0].pay_token;
r = await post({ action: 'paylink', pay: payTok }, null);
let linkInit = calls.filter((c) => c.url.endsWith('/transaction/initialize')).pop()?.body;
check('someone else pays with the pay link without signing in or typing an email, and comes back to the pay link page',
  r.url && /^paid\d+@shopdesk\.com\.ng$/.test(linkInit.email) && linkInit.amount === 1773200 && linkInit.callback_url.endsWith('/pay/' + payTok), linkInit);
r = await post({ action: 'paylink', pay: payTok }, 'admin');
linkInit = calls.filter((c) => c.url.endsWith('/transaction/initialize')).pop()?.body;
check('a signed-in payer gets the Paystack receipt at their account email', r.url && linkInit.email === 'edge-admin@example.com', linkInit);
r = await post({ action: 'paylink', pay: crypto.randomUUID() }, null);
check('a wrong pay link is refused', /pay link isn.t right/.test(r.error || ''), r);
ENV.PAYSTACK_SECRET_KEY = 'sk_live_abc';
r = await post({ action: 'pay', token: tok }, 'cust');
ENV.PAYSTACK_SECRET_KEY = 'sk_test_abc';
const init = calls.filter((c) => c.url.endsWith('/transaction/initialize')).pop()?.body;
check('paying returns the Paystack page', r.url === 'https://checkout.paystack.com/abc' && /^SD/.test(r.reference), r);
// 17,250 due: the customer pays ShopDesk’s ₦50 and the card fee (₦432, enough for Flutterwave’s too) on top; ShopDesk's share is delivery plus both,
// and Paystack takes its fee from ShopDesk's share, so the shop gets its 15,000 in full
check('goods to the shop subaccount, delivery and the card fee to ShopDesk', init.subaccount === 'ACCT_shop1' && init.amount === 1773200 && init.transaction_charge === 273200 && init.bearer === 'account', init);
const psFee = Math.min(Math.ceil(init.amount * 0.015) + 10000, 200000);
check('after Paystack takes its fee, ShopDesk still has the delivery fee and its own fee', init.transaction_charge - psFee >= 230000, psFee);
const sub = calls.find((c) => c.url.endsWith('/subaccount'));
check('with the live key, the subaccount uses the shop bank details', sub.body.settlement_bank === '999992' && sub.body.account_number === '0123456780', sub.body);

paidKobo = 1773200;
const ev = JSON.stringify({ event: 'charge.success', data: { reference: r.reference, amount: paidKobo } });
let h = await post(ev, null, 'paystack', { 'x-paystack-signature': 'nope' });
check('a webhook with a bad signature is refused', h.status === 401, h);
const sig = crypto.createHmac('sha512', ENV.PAYSTACK_SECRET_KEY).update(ev).digest('hex');
h = await post(ev, null, 'paystack', { 'x-paystack-signature': sig });
let [o] = await sql`select status, amount_paid from orders where id = ${ord.id}`;
check('the Paystack webhook marks the order paid with what was due, not the card fee', h.ok && o.status === 'paid' && o.amount_paid === 17250, o);
r = await post({ action: 'check', reference: init.reference }, null);
check('checking again says paid', r.paid === true, r);

r = await post({ action: 'book', order: ord.id }, 'shop');
check('booking needs every item packed', /packed/.test(r.error || ''), r);
await sql`update order_items set packed = true where order_id = ${ord.id}`;
labelFails = 1;
r = await post({ action: 'book', order: ord.id }, 'shop');
const labels = calls.filter((c) => c.url.endsWith('/shipping/labels'));
check('an expired booking token is fetched again and the same courier booked', r.courier === 'Kwik' && labels.length === 2 && labels[1].body.courier_id === 'kwik' && labels[1].body.request_token !== labels[0].body.request_token, { r, labels });
[o] = await sql`select o.status, o.rider_name, o.rider_phone, sh.sb_order, sh.cost, sh.price from orders o join shipments sh on sh.order_id = o.id where o.id = ${ord.id}`;
check('the order goes out with the courier', o.status === 'out' && o.rider_name === 'Kwik' && o.sb_order === 'SB-777' && o.cost === 1900 && o.price === 2250, o);

await sql`update shipments set updated_at = now() - interval '5 minutes' where order_id = ${ord.id}`;
r = await post({ action: 'track', token: tok }, null);
check('tracking asks the courier service and saves the rider', r.shipment?.status === 'in_transit' && r.shipment.rider?.name === 'Musa' && r.shipment.tracking_code === 'KW123' && r.shipment.steps?.length === 1, r);
const listed = calls.filter((c) => c.url.includes('/labels/list/')).length;
await post({ action: 'track', token: tok }, null);
check('tracking again within a minute does not ask again', calls.filter((c) => c.url.includes('/labels/list/')).length === listed, listed);

const sev = JSON.stringify({ event: 'shipment.status.changed', order_id: 'SB-777', status: 'completed', package_status: [{ status: 'Delivered', datetime: '2030-01-02T15:00:00Z' }] });
h = await post(sev, null, 'shipbubble', { 'x-ship-signature': 'bad' });
check('a Shipbubble webhook with a bad signature is refused', h.status === 401, h);
const ssig = crypto.createHmac('sha512', ENV.SHIPBUBBLE_API_KEY).update(sev).digest('hex');
h = await post(sev, null, 'shipbubble', { 'x-ship-signature': ssig });
[o] = await sql`select status, received_by from orders where id = ${ord.id}`;
check('the delivered webhook marks the order delivered', h.ok && o.status === 'delivered' && o.received_by === 'shop', o);

const banks = { paystack: (path) => fakeFetch('https://api.paystack.co' + path).then((x) => x.json()).then((j) => j.data) };
const codes = await Promise.all(['Access Bank', 'GTBank', 'UBA', 'First Bank', 'Other bank'].map((b) => bankCode(banks, b)));
check('banks named in the shop form match Paystack (the shortest name wins), and Other bank has none', codes.join() === '044,058,033,011,', codes);

r = await post({ action: 'bank', account_number: '2012345678' }, 'shop');
check('with a test key the account check is off', r.available === false, r);
ENV.PAYSTACK_SECRET_KEY = 'sk_live_abc';
r = await post({ action: 'bank', account_number: '2012345678' }, 'shop');
check('an account number finds its bank and name', r.available && r.matches.length === 1 && r.matches[0].bank === 'Kuda' && r.matches[0].account_name === 'ADA OKAFOR', r);
r = await post({ action: 'bank', account_number: '2012345678', bank: 'GTBank' }, 'shop');
check('the bank the shop picked is checked alone', r.available && r.matches.length === 0, r);
r = await post({ action: 'bank', account_number: '2012345678' }, null);
check('only signed-in people can check accounts', /Sign in/.test(r.error || ''), r);
check('the bank code check works (044 + 012345678 gives 4, so 0123456784 fits Access Bank)', nubanOk('044', '0123456784') && !nubanOk('044', '0123456781'), null);
check('phone-number banks are always tried, other banks only when the number fits', likelyBanks('0123456784').includes('Access Bank') && !likelyBanks('0123456781').includes('Access Bank') && likelyBanks('0123456784').slice(0, 4).join() === 'OPay,PalmPay,Moniepoint,Kuda', likelyBanks('0123456784'));

r = await post({ action: 'status' }, 'shop');
check('only Admin sees the keys status', r.error === 'Not allowed.', r);
r = await post({ action: 'status' }, 'admin');
check('Admin sees live or test mode and the wallet', r.paystack?.mode === 'live' && r.courier?.mode === 'test' && r.courier.balance === 25001, r);

ENV.PAYSTACK_SECRET_KEY = '';
r = await post({ action: 'bank', account_number: '2012345678' }, 'shop');
check('without a live gateway key the check is simply off', r.available === false, r);
ENV.FLW_SECRET_KEY = 'FLWSECK-live-1';
r = await post({ action: 'bank', account_number: '2012345678' }, 'shop');
check('with Paystack not live, Flutterwave finds the bank and the name on the account', r.available && r.matches.length === 1 && r.matches[0].bank === 'Kuda' && r.matches[0].account_name === 'ADA OKAFOR', r);
ENV.FLW_SECRET_KEY = 'FLWSECK_TEST-1';
r = await post({ action: 'bank', account_number: '2012345678' }, 'shop');
check('Flutterwave test keys can’t look up real accounts, so the check is off', r.available === false, r);
ENV.FLW_SECRET_KEY = '';
ENV.SHIPBUBBLE_API_KEY = '';
r = await post({ action: 'quote', order: ord.id }, 'shop');
check('a database check message comes through as it is', /locked once paid/.test(r.error || ''), r);
r = await post({ action: 'nope' }, 'shop');
check('an unknown action is refused', r.status === 400, r);

// ---------- Monnify and Flutterwave, beside Paystack ----------
const asAdmin = (p) => sql.begin(async (tx) => { await tx`select set_config('request.jwt.claim.sub', ${ADMIN}, true)`; await tx`select admin_save_settings(${sql.json(p)})`; });
const newOrder = () => sql.begin(async (tx) => {
  await tx`select set_config('request.jwt.claim.sub', ${CUST}, true)`;
  await tx`set local role authenticated`;
  return (await tx`select place_order('edgeshop', ${sql.json({ name: 'Bola', phone: '08035556666', mode: 'pickup' })}, ${sql.json([{ product_id: prod.id, qty: 1 }])})->>'token' as t`)[0].t;
});
await sql`update products set stock = 20 where id = ${prod.id}`;
Object.assign(ENV, { PAYSTACK_SECRET_KEY: 'sk_live_abc', MONNIFY_API_KEY: 'MK_PROD_abc', MONNIFY_SECRET_KEY: 'mn-secret', MONNIFY_CONTRACT_CODE: '7059707855',
  FLW_SECRET_KEY: 'FLWSECK-abc-X', FLW_WEBHOOK_HASH: 'hush' });
await sql`update shops set pay_test = false where id = ${shop.id}`;
await asAdmin({ online_pay_on: true });
const t2 = await newOrder();
r = await post({ action: 'pay', token: t2, via: 'monnify' }, 'cust');
check('a gateway Admin hasn’t switched on can’t be used', /Monnify isn.t on/.test(r.error || ''), r);
await asAdmin({ pay_gateways: ['paystack', 'monnify', 'flutterwave'] });
r = await post({ action: 'pay', token: t2, via: 'monnify' }, 'cust');
const mSub = calls.filter((c) => c.url.endsWith('/api/v1/sub-accounts')).pop()?.body;
const mInit = calls.filter((c) => c.url.endsWith('/init-transaction')).pop()?.body;
check('Monnify: the shop gets a payout account for its own bank account, and exactly its share is split to it',
  r.url && mSub?.[0].accountNumber === '0123456780' && mSub[0].bankCode === '999992' && mSub[0].email === 'edge-shop@example.com'
  && mInit.incomeSplitConfig?.[0].subAccountCode === 'MFY_SUB_1' && mInit.incomeSplitConfig[0].splitAmount === 15000 && mInit.incomeSplitConfig[0].feePercentage === 0
  && mInit.amount > 15000 && mInit.contractCode === '7059707855' && mInit.redirectUrl.endsWith('/o/' + t2), { mSub, mInit });
check('Monnify live keys use the live address, signed in with the key and secret', calls.some((c) => c.url === 'https://api.monnify.com/api/v1/auth/login'), null);
const mRef = mInit.paymentReference;
r = await post({ eventType: 'SUCCESSFUL_TRANSACTION', eventData: { paymentReference: mRef, paymentStatus: 'PAID' } }, null, 'monnify');
let row = (await sql`select status, provider from online_payments where reference = ${mRef}`)[0];
check('a Monnify message alone doesn’t mark an order paid: Monnify is asked first', row.status === 'started' && row.provider === 'monnify', row);
gw.monnify = mInit.amount;
r = await post({ eventType: 'SUCCESSFUL_TRANSACTION', eventData: { paymentReference: mRef } }, null, 'monnify');
row = (await sql`select p.status, o.status as ostatus from online_payments p join orders o on o.id = p.order_id where p.reference = ${mRef}`)[0];
check('when Monnify confirms the payment, the order is paid', row.status === 'paid' && row.ostatus === 'paid', row);
r = await post({ action: 'check', reference: mRef }, null);
check('the order page check works for a Monnify payment', r.paid === true, r);
const t3 = await newOrder();
const subsBefore = calls.filter((c) => c.url.endsWith('/api/v1/sub-accounts')).length;
r = await post({ action: 'pay', token: t3, via: 'flutterwave' }, 'cust');
const fSub = calls.filter((c) => c.url.endsWith('/v3/subaccounts')).pop()?.body;
const fInit = calls.filter((c) => c.url.endsWith('/v3/payments')).pop()?.body;
check('Flutterwave: a payout account for the shop bank account, and exactly its share goes to it',
  r.url && fSub?.account_number === '0123456780' && fSub.account_bank === '999992' && fSub.business_email === 'edge-shop@example.com' && fInit.subaccounts?.[0].id === 'RS_1'
  && fInit.subaccounts[0].transaction_charge_type === 'flat_subaccount' && fInit.subaccounts[0].transaction_charge === 15000 && fInit.redirect_url.endsWith('/o/' + t3), { fSub, fInit });
// Flutterwave takes 2% (at most ₦2,000) plus 7.5% VAT, and ₦50 stamp duty from ₦10,000, all from ShopDesk's part
const flwCost = Math.min(fInit.amount * 0.02, 2000) * 1.075 + (fInit.amount >= 10000 ? 50 : 0);
check('after Flutterwave’s fee, VAT and stamp duty, ShopDesk still has its own ₦50',
  fInit.amount - 15000 - flwCost >= 50, { amount: fInit.amount, flwCost });
r = await post({ event: 'charge.completed', data: { tx_ref: fInit.tx_ref } }, null, 'flutterwave', { 'verif-hash': 'wrong' });
check('a Flutterwave message without the secret hash is refused', r.status === 401, r);
gw.flutterwave = fInit.amount;
r = await post({ event: 'charge.completed', data: { tx_ref: fInit.tx_ref } }, null, 'flutterwave', { 'verif-hash': 'hush' });
row = (await sql`select status, provider from online_payments where reference = ${fInit.tx_ref}`)[0];
check('when Flutterwave confirms the payment, the order is paid', row.status === 'paid' && row.provider === 'flutterwave', row);
// the customer had opened a second payment for the same order, and it went through too
await sql`insert into online_payments (reference, order_id, shop_id, amount, delivery_part, fee, service, provider, split)
  select 'SDDOUBLE-0001', order_id, shop_id, amount, delivery_part, fee, service, 'flutterwave', true from online_payments where reference = ${fInit.tx_ref}`;
r = await post({ event: 'charge.completed', data: { tx_ref: 'SDDOUBLE-0001' } }, null, 'flutterwave', { 'verif-hash': 'hush' });
const fRefund = calls.filter((c) => /\/v3\/transactions\/FLWSDDOUBLE-0001\/refund$/.test(c.url)).pop()?.body;
row = (await sql`select refund_status, refund_amount from online_payments where reference = 'SDDOUBLE-0001'`)[0];
let debt = (await sql`select amount, recovered, cleared_at from shop_debts where shop_id = ${shop.id}`)[0];
let told = (await sql`select count(*)::int n from notifications where kind = 'refund' and title = 'Refund on its way' and order_id = (select order_id from online_payments where reference = 'SDDOUBLE-0001')`)[0].n;
check('paid twice: all of the second payment goes back to the customer by itself, they are told, and the shop owes back the share it got',
  fRefund?.amount === fInit.amount && row.refund_status === 'done' && row.refund_amount === fInit.amount && debt?.amount === 15000 && told === 1, { fRefund, row, debt, told });
const t3b = await newOrder();
r = await post({ action: 'pay', token: t3b, via: 'flutterwave' }, 'cust');
const fInit2 = calls.filter((c) => c.url.endsWith('/v3/payments')).pop()?.body;
check('the shop’s next sale covers what it owes: none of this one goes to the shop', r.url && !fInit2.subaccounts, fInit2);
gw.flutterwave = fInit2.amount;
r = await post({ action: 'check', reference: fInit2.tx_ref }, null);
debt = (await sql`select amount, recovered, cleared_at from shop_debts where shop_id = ${shop.id}`)[0];
const said = (await sql`select body from shop_messages where shop_id = ${shop.id} order by id desc limit 1`)[0]?.body || '';
check('once paid, the debt is cleared and the shop is told', r.paid && debt.recovered === 15000 && debt.cleared_at && /You owe nothing now/.test(said), { r, debt, said });
const t3c = await newOrder();
r = await post({ action: 'pay', token: t3c, via: 'flutterwave' }, 'cust');
const ref3c = r.reference;
r = await post({ action: 'pay', token: t3c, via: 'flutterwave' }, 'cust');
check('tapping Pay again after the first payment went through opens no second payment', r.paid === true && !r.url, r);
row = (await sql`select status from online_payments where reference = ${ref3c}`)[0];
check('… and the first payment marks the order paid', row.status === 'paid', row);
await sql`insert into online_payments (reference, order_id, shop_id, amount, provider) select 'SDDOUBLE-0002', order_id, shop_id, amount, 'flutterwave' from online_payments where reference = ${ref3c}`;
gw.refundFail = true;
r = await post({ event: 'charge.completed', data: { tx_ref: 'SDDOUBLE-0002' } }, null, 'flutterwave', { 'verif-hash': 'hush' });
row = (await sql`select refund_status from online_payments where reference = 'SDDOUBLE-0002'`)[0];
const alert = (await sql`select body from notifications n join online_payments p on p.reference = 'SDDOUBLE-0002' where n.user_id = ${ADMIN} and n.title = 'Refund failed: do it by hand' and n.created_at >= p.created_at`).map((x) => x.body);
check('if the refund fails (no balance), you are alerted to do it by hand', row.refund_status === 'failed' && alert.length === 1, { row, alert });
gw.refundFail = false;
gw.flutterwave = fInit.amount;
await sql`update orders set created_at = created_at - interval '2 minutes' where shop_id = ${shop.id}`; // past the 10-orders-a-minute limit
const t4 = await newOrder();
r = await post({ action: 'pay', token: t4, via: 'monnify' }, 'cust');
check('the shop’s Monnify payout account is made once, not for every payment', calls.filter((c) => c.url.endsWith('/api/v1/sub-accounts')).length === subsBefore, null);
ENV.MONNIFY_API_KEY = 'MK_TEST_abc';
const t5 = await newOrder();
r = await post({ action: 'pay', token: t5, via: 'monnify' }, 'cust');
check('with Monnify test keys, only test shops can pay with Monnify', /isn.t on yet/.test(r.error || ''), r);
await sql`update shops set pay_test = true where id = ${shop.id}`;
r = await post({ action: 'pay', token: t5, via: 'monnify' }, 'cust');
const tInit = calls.filter((c) => c.url.endsWith('/init-transaction')).pop();
check('a test shop pays through the Monnify sandbox, with no split', r.url && tInit.url.startsWith('https://sandbox.monnify.com') && !tInit.body.incomeSplitConfig, tInit);
r = await post({ action: 'status' }, 'admin');
check('Admin sees each gateway’s keys: live or test', r.monnify?.mode === 'test' && r.monnify.set && r.flutterwave?.mode === 'live', r);
await sql`update shops set pay_test = false where id = ${shop.id}`;
// the customer picks how they pay (bank app, or card and USSD); ShopDesk picks the gateway
ENV.MONNIFY_API_KEY = 'MK_PROD_abc';
await sql`update orders set status = 'cancelled' where public_token in (${t4}::uuid, ${t5}::uuid)`;
const t6 = await newOrder();
r = await post({ action: 'pay', token: t6, how: 'bank' }, 'cust');
let pInit = calls.filter((c) => c.url.endsWith('/transaction/initialize')).pop()?.body;
check('a bank-app payment opens on the transfer screen, with the first gateway Admin has on', r.url && pInit.reference === r.reference && pInit.channels?.join() === 'bank_transfer', pInit);
gw.paystackDown = true;
const t7 = await newOrder();
r = await post({ action: 'pay', token: t7, how: 'card' }, 'cust');
const mCard = calls.filter((c) => c.url.endsWith('/init-transaction')).pop()?.body;
row = (await sql`select provider from online_payments where reference = ${mCard.paymentReference}`)[0];
check('when Paystack is down, the payment moves to Monnify by itself, card only', r.url && mCard.paymentReference === r.reference && mCard.paymentMethods.join() === 'CARD' && row.provider === 'monnify', { r, mCard, row });
await asAdmin({ pay_gateways: ['paystack'] });
await sql`update orders set status = 'cancelled' where public_token = ${t7}::uuid`;
const t7b = await newOrder();
r = await post({ action: 'pay', token: t7b, how: 'card' }, 'cust');
check('with every gateway down, the customer is told to pay the shop straight', /isn.t working right now|Paystack isn.t working/.test(r.error || ''), r);
await sql`update orders set status = 'cancelled' where public_token = ${t7b}::uuid`;
gw.paystackDown = false;

// ---------- Fez beside Shipbubble ----------
check('the state is read from an address: a named state wins, then a known town',
  stateIn('2, Agbesanmi Street, Akute Undertaking, Akute, Ogun State') === 'Ogun' && stateIn('3 Admiralty Way, Lekki Phase 1') === 'Lagos'
  && stateIn('Plot 5, Wuse 2') === 'FCT' && stateIn('Lagos-Ibadan Expressway, Mowe') === 'Ogun' && stateIn('12 Aba Road, Port Harcourt') === 'Rivers'
  && stateIn('Somewhere far away') === null, null);
Object.assign(ENV, { SHIPBUBBLE_API_KEY: 'sb_sandbox_xyz', FEZ_USER_ID: 'G-1234', FEZ_PASSWORD: 'fz-pass' });
await asAdmin({ online_pay_on: true, delivery_on: true, delivery_margin: 200, pay_gateways: ['paystack'] });
await sql`update shops set pay_test = false where id = ${shop.id}`;
const fezOrder = () => sql.begin(async (tx) => {
  await tx`select set_config('request.jwt.claim.sub', ${CUST}, true)`;
  await tx`set local role authenticated`;
  return (await tx`select place_order('edgeshop', ${sql.json({ name: 'Bola', phone: '08035556666', mode: 'delivery', address: '3 Admiralty Way, Lekki Phase 1', area: 'Lekki' })},
    ${sql.json([{ product_id: prod.id, qty: 2 }])})->>'token' as t`)[0].t;
});
const f1 = await fezOrder();
const [fo] = await sql`select id from orders where public_token = ${f1}`;
r = await post({ action: 'quote', order: fo.id }, 'shop');
check('with Fez test keys, a real shop only gets Shipbubble prices', r.list?.length === 2 && !r.list.some((q) => q.courier_id === 'fez'), r);
await sql`update shops set pay_test = true where id = ${shop.id}`;
r = await post({ action: 'quote', order: fo.id }, 'shop');
check('Shipbubble comes first: while its couriers can take the order, Fez isn’t offered', r.list?.length === 2 && !r.list.some((q) => q.courier_id === 'fez'), r.list);
sbNoRates = true;
const signIns = calls.filter((c) => c.url.endsWith('/v1/user/authenticate')).length;
r = await post({ action: 'quote', order: fo.id }, 'shop');
sbNoRates = false;
const fq = r.list?.find((q) => q.courier_id === 'fez');
const fcost = calls.filter((c) => c.url.endsWith('/v1/order/cost')).pop()?.body;
check('when no Shipbubble courier can take it, a test shop gets Fez, priced with VAT and surcharge, margin added, rounded',
  r.list?.length === 1 && fq?.name === 'Fez Delivery' && fq.price === 2550 && fq.eta_text === 'Within 1–2 days' && fq.cheapest, r.list);
check('Fez is asked for Lagos to Lagos, with the parcel weight', fcost?.state === 'Lagos' && fcost.pickUpState === 'Lagos' && fcost.weight === 1, fcost);
check('Fez signs in once for a request and sends its token and secret key', calls.filter((c) => c.url.endsWith('/v1/user/authenticate')).length - signIns === 1, null);
r = await post({ action: 'pick', order: fo.id, courier_id: 'fez', service_code: 'door' }, 'shop');
check('picking Fez sets the fee', r.price === 2550 && r.name === 'Fez Delivery', r);
await sql`update order_items set packed = true where order_id = ${fo.id}`;
const [due] = await sql`select items_total + delivery_fee as due from orders where id = ${fo.id}`;
await sql`insert into online_payments (reference, order_id, shop_id, amount, delivery_part, fee, service, status, paid_at) values ('SDFEZTEST-1', ${fo.id}, ${shop.id}, ${due.due}, 2550, 0, 0, 'paid', now())`;
await sql`update orders set status = 'paid', amount_paid = ${due.due}, paid_at = now() where id = ${fo.id}`;
r = await post({ action: 'book', order: fo.id }, 'shop');
const fb = calls.filter((c) => c.url.endsWith('/v1/order')).pop()?.body?.[0];
check('booking Fez collects from the shop address, with the shop as the sender', r.courier === 'Fez Delivery'
  && fb?.pickUpAddress === '5 Herbert Macaulay Way, Yaba, Lagos' && fb.pickUpState === 'Lagos' && fb.recipientState === 'Lagos'
  && fb.thirdparty === 'true' && fb.senderName === 'Edge Shoes' && fb.senderPhone === '08031112222' && fb.recipientPhone === '08035556666'
  && fb.valueOfItem === '30000' && fb.uniqueID === fb.BatchID, { r, fb });
let [fs1] = await sql`select o.status, o.rider_name, sh.provider, sh.sb_order, sh.cost, sh.price from orders o join shipments sh on sh.order_id = o.id where o.id = ${fo.id}`;
check('the order goes out with Fez, and the shipment remembers it is Fez', fs1?.status === 'out' && fs1.rider_name === 'Fez Delivery' && fs1.provider === 'fez'
  && fs1.sb_order === 'FZ12345678' && fs1.cost === 2350 && fs1.price === 2550, fs1);
await sql`update shipments set updated_at = now() - interval '5 minutes' where order_id = ${fo.id}`;
r = await post({ action: 'track', token: f1 }, null);
check('tracking asks Fez and keeps its steps in order', r.shipment?.status === 'picked_up' && r.shipment.steps?.length === 2 && r.shipment.steps[0].status === 'Order created', r);
fz.status = 'Delivered';
h = await post({ orderNumber: 'NOT-OURS', status: 'Delivered' }, null, 'fez');
check('a Fez message about an order ShopDesk doesn’t know is ignored', h.ok, h);
h = await post({ orderNumber: 'FZ12345678', status: 'Delivered' }, null, 'fez');
[fs1] = await sql`select status from orders where id = ${fo.id}`;
check('Fez’s webhook is checked with Fez, then the order is delivered', h.ok && fs1.status === 'delivered', fs1);
r = await post({ action: 'status' }, 'admin');
check('Admin sees Fez’s keys, and Fez is told where to send updates', r.fez?.set && r.fez.mode === 'test' && r.fez.hook
  && calls.some((c) => c.url.endsWith('/v1/webhooks/store') && c.body.webhook === 'https://x.supabase.co/functions/v1/money?hook=fez'), r.fez);
Object.assign(ENV, { FEZ_USER_ID: '', FEZ_PASSWORD: '', FEZ_SECRET_KEY: 'fz-live-key' });
r = await post({ action: 'status' }, 'admin');
check('with the secret key from the Fez portal, Fez is live', r.fez?.mode === 'live', r.fez);
const f2 = await fezOrder();
const [fo2] = await sql`select id from orders where public_token = ${f2}`;
const before = calls.length;
sbNoRates = true;
r = await post({ action: 'quote', order: fo2.id }, 'shop');
sbNoRates = false;
const live = calls.slice(before).filter((c) => c.url.includes('fezdelivery'));
check('live Fez: every shop gets its price, from the live address with the key on the call and no sign-in',
  r.list?.some((q) => q.courier_id === 'fez') && live.length === 1 && live[0].url === 'https://api.fezdelivery.co/v1/order/cost'
  && live[0].headers?.['secret-key'] === 'fz-live-key' && !live[0].headers?.Authorization, { list: r.list, live });
const fezWords = { 'Pending Pick-Up': 'pending', 'Assigned To A Rider': 'rider_assigned', 'Picked-Up': 'picked_up', 'Dispatched': 'in_transit',
  'Out For Delivery': 'out_for_delivery', 'Delivered': 'delivered', 'Returned': 'returned', 'Cancelled': 'cancelled' };
check('a rider assigned by Fez is not "out for delivery" before the parcel is even picked up',
  Object.entries(fezWords).every(([w, s]) => fezStatus(w) === s), Object.keys(fezWords).map((w) => [w, fezStatus(w)]));
ENV.FEZ_SECRET_KEY = '';
await sql`update shops set pay_test = false where id = ${shop.id}`;

// ---------- refunds that go back by themselves, changing a courier, and checking shops' bank accounts ----------
Object.assign(ENV, { FLW_SECRET_KEY: 'FLWSECK-live-1', FEZ_USER_ID: 'G-1234', FEZ_PASSWORD: 'fz-pass' });
gw.refundFail = false;
await sql`update refunds set status = 'done' where status = 'due'`; // left by the database tests
const [paidFlw] = await sql`select order_id, reference from online_payments where reference = ${fInit.tx_ref}`;
await sql`select refund_online(${paidFlw.order_id}, 1000, 'test refund')`;
let mark = calls.length;
r = await post({ action: 'refunds' }, null);
let rfCall = calls.slice(mark).find((c) => /\/v3\/transactions\/[^/]+\/refund$/.test(c.url));
let [rf] = await sql`select status from refunds where order_id = ${paidFlw.order_id} order by id desc limit 1`;
told = (await sql`select count(*)::int n from notifications where order_id = ${paidFlw.order_id} and kind = 'refund' and body like '₦1,000 %'`)[0].n;
check('a waiting refund goes back through the gateway that took the payment, and the customer is told',
  r.sent === 1 && rfCall?.url.endsWith('/v3/transactions/FLW' + paidFlw.reference + '/refund') && rfCall.body.amount === 1000 && rf.status === 'done' && told === 1, { r, rfCall, rf, told });
mark = calls.length;
r = await post({ action: 'refunds' }, null);
check('… and is never sent twice', r.claimed === 0 && !calls.slice(mark).some((c) => /refund$/.test(c.url)), r);
gw.refundFail = true;
await sql`select refund_online(${paidFlw.order_id}, 500, 'test refund')`;
r = await post({ action: 'refunds' }, null);
[rf] = await sql`select status, note from refunds where order_id = ${paidFlw.order_id} order by id desc limit 1`;
const flagged = (await sql`select count(*)::int n from notifications where user_id = ${ADMIN} and title = 'Refund failed: check it'`)[0].n;
check('a refund that fails (no balance) is left for you to try again, and you are alerted', r.sent === 0 && rf.status === 'failed' && /Insufficient/.test(rf.note) && flagged >= 1, { r, rf, flagged });
gw.refundFail = false;
await sql`update shop_debts set cleared_at = now() where shop_id = ${shop.id} and cleared_at is null`;

// a Fez booking that wasn't picked up: cancelled with Fez, and the cheapest other courier booked at the customer's price
const f3 = await fezOrder();
const [fo3] = await sql`select id from orders where public_token = ${f3}`;
await sql`update orders set delivery_fee = 2550, delivery_by = 'shopdesk', confirmed_at = now(), status = 'out', out_at = now(), amount_paid = items_total + 2550, paid_at = now(),
  rider_name = 'Fez Delivery', delivery_quote = '{"courier_id":"fez","service_code":"door","name":"Fez Delivery","price":2550,"cost":2350}' where id = ${fo3.id}`;
await sql`update order_items set packed = true where order_id = ${fo3.id}`;
await sql`insert into online_payments (reference, order_id, shop_id, amount, delivery_part, status, paid_at, provider, split) values ('SDFEZTEST-3', ${fo3.id}, ${shop.id}, 32550, 2550, 'paid', now(), 'flutterwave', true)`;
await sql`insert into shipments (order_id, shop_id, sb_order, courier, status, provider, cost, price, created_at) values (${fo3.id}, ${shop.id}, 'FZ99999999', 'Fez Delivery', 'rider_assigned', 'fez', 2350, 2550, now() - interval '30 hours')`;
r = await post({ action: 'recourier', order: fo3.id }, 'cust');
check('only the shop can change its courier', /not found/i.test(r.error || ''), r);
labelId = 'SB-888';
mark = calls.length;
r = await post({ action: 'recourier', order: fo3.id }, 'shop');
const del = calls.slice(mark).find((c) => c.url.endsWith('/v1/order') && c.method === 'DELETE');
const [moved] = await sql`select o.status, o.delivery_quote->>'price' as price, sh.provider, sh.sb_order, sh.courier from orders o join shipments sh on sh.order_id = o.id where o.id = ${fo3.id}`;
check('changing the courier cancels Fez, books the cheapest other courier, and the customer’s price stays',
  r.courier === 'Kwik' && del?.body?.orderNo === 'FZ99999999' && moved?.status === 'out' && moved.provider === 'shipbubble' && moved.sb_order === 'SB-888' && moved.price === '2550',
  { r, del: del?.body, moved });
await sql`select money_ship_update('SB-888', '{"status":"picked_up"}')`;
r = await post({ action: 'recourier', order: fo3.id }, 'shop');
check('… once it has the parcel it can’t be changed', /already has it/.test(r.error || ''), r);

// your check of every shop's bank account name
await sql`delete from shops where slug = 'adashop'`;
await sql`insert into auth.users values ('c7700000-0000-4000-8000-000000000005', 'ada-wears@example.com') on conflict do nothing`;
await sql`insert into shops (owner_id, name, slug, bank, account_number, account_name, whatsapp, sells, location, status, id_name)
  values ('c7700000-0000-4000-8000-000000000005', 'Ada Wears', 'adashop', 'Kuda', '2012345678', 'Okafor Ada', '08031110000', 'Clothes', 'Lekki', 'active', 'ADA OKAFOR')`;
r = await post({ action: 'bankcheck' }, 'shop');
check('only you can check every shop’s bank account', r.error === 'Not allowed.', r);
r = await post({ action: 'bankcheck' }, 'admin');
const ada = r.shops?.find((x) => x.slug === 'adashop'), edge = r.shops?.find((x) => x.slug === 'edgeshop');
check('the bank’s name is checked against the name the shop gave and the name on its ID, and the account number stays hidden',
  ada?.ok === true && ada.bank_name === 'ADA OKAFOR' && ada.account === '••••5678' && edge?.ok === false && edge.bank_name === null, r.shops);
await sql`delete from shops where slug = 'adashop'`;

await sql.begin(async (tx) => { await tx`select set_config('request.jwt.claim.sub', ${ADMIN}, true)`; await tx`select admin_save_settings('{"online_pay_on":false,"delivery_on":false}')`; });
await sql.end();
console.log(fails ? fails + ' failed' : 'all passed');
process.exit(fails ? 1 : 0);
