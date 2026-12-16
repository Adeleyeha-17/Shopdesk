// Browser tests on a phone-sized screen, against the demo build (demo/dist): the real app with the in-browser
// sample database, so nothing here touches live data.
//   npm run build:demo && npm run test:e2e
// Each step prints PASS or FAIL. A failing step saves a screenshot to tests/e2e/out/ and the run exits with 1.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../../demo/dist');
const out = path.join(here, 'out');
const photo = path.join(here, 'fixtures/product.jpg');
const video = path.join(here, 'fixtures/clip.mp4');
const longVideo = path.join(here, 'fixtures/long.webm'); // 25 seconds: over the limit
const KEY = 'shopdesk-demo-v9';
const TYPES = {
  '.html': 'text/html',
  '.js': 'text/javascript',
  '.css': 'text/css',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.webp': 'image/webp',
  '.json': 'application/json',
};

if (!fs.existsSync(path.join(root, 'demo/index.html'))) {
  console.error('demo/dist is missing. Run npm run build:demo first.');
  process.exit(1);
}
fs.rmSync(out, { recursive: true, force: true });
fs.mkdirSync(out, { recursive: true });

const server = http.createServer((req, res) => {
  const file = path.join(root, decodeURIComponent(new URL(req.url, 'http://x').pathname));
  if (!file.startsWith(root) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
    res.writeHead(404).end();
    return;
  }
  res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream' });
  fs.createReadStream(file).pipe(res);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const origin = `http://127.0.0.1:${server.address().port}`;
const url = `${origin}/demo/index.html`;

const browser = await chromium.launch({
  args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream'],
}); // a test camera for the selfie
const context = await browser.newContext({
  viewport: { width: 390, height: 844 },
  deviceScaleFactor: 1,
  timezoneId: 'Africa/Lagos',
  acceptDownloads: true,
  permissions: ['camera'],
});
const p = await context.newPage();
const pageErrors = [];
p.on('pageerror', (e) => {
  pageErrors.push(e.message);
  if (process.env.SHOW_ERRORS) console.log('PAGE ERROR', e.message.slice(0, 300));
});
p.setDefaultTimeout(8000);

let failures = 0;
let n = 0;
async function step(name, fn) {
  n++;
  try {
    await fn();
    console.log(`PASS  ${name}`);
  } catch (e) {
    failures++;
    console.log(`FAIL  ${name}\n      ${String(e.message || e).split('\n')[0]}`);
    await p
      .screenshot({ path: path.join(out, `${String(n).padStart(2, '0')}-failed.png`), fullPage: true })
      .catch(() => {});
  }
}
const expect = (ok, what) => {
  if (!ok) throw new Error(what);
};
const pause = (ms) => p.waitForTimeout(ms);
const text = async () => (await p.locator('body').innerText()).replace(/\s+/g, ' ');
async function see(t) {
  await p.getByText(t, { exact: false }).first().waitFor();
}
async function as(who) {
  await p.getByRole('button', { name: who, exact: true }).click();
  await pause(500);
  await p
    .locator('button:has-text("Not now")')
    .first()
    .click({ timeout: 1000 })
    .catch(() => {});
}
// change the demo's saved state, then reload: used where the demo bar has no button for it
async function patch(fn, where) {
  await pause(400);
  await p.evaluate(
    ([key, src, where]) => {
      const S = JSON.parse(localStorage.getItem(key));
      new Function('return ' + src)()(S);
      if (where) S.path = where;
      localStorage.setItem(key, JSON.stringify(S));
    },
    [KEY, fn.toString(), where || null],
  );
  await p.reload();
  await p.locator('.demo-bar').waitFor();
  await p
    .locator('button:has-text("Not now")')
    .first()
    .click({ timeout: 1000 })
    .catch(() => {});
}
const nav = (label) => p.locator(`nav >> text=${label}`).click();
let code = '';
const card = () => p.locator(`article.card:has-text("${code}")`).first();

await p.goto(url);
await p.locator('.demo-bar').waitFor();
await p.evaluate((key) => localStorage.removeItem(key), KEY);
await p.reload();
await p.locator('.demo-bar').waitFor();

const tab = (label) => p.locator(`nav.tabs a.tab:has-text("${label}")`);

// ---------------- ShopDesk Delivery and Pay online (on in the demo): every delivery goes with a courier and is paid online ----------------
let code2 = '';
const card2 = () => p.locator(`article.card:has-text("${code2}")`).first();
await step(
  'with ShopDesk Delivery on, a new delivery order needs a courier: the shop gets prices and picks one',
  async () => {
    await as('Customer');
    await p.locator('.pcard').first().waitFor();
    await p.locator('.pcard:not(:has(.pname:text-is("Hair growth oil"))) button[data-inc]').first().click();
    await tab('Cart').click();
    await p.locator('button:has-text("Checkout")').click();
    await see('Place order');
    await p.locator('button:has-text("Place order")').click();
    await see('Waiting for the shop');
    code2 = (await text()).match(/Order ([A-Z]{2,4}-\d+)/)[1];
    await as('Shop owner');
    await nav('Orders');
    await p.locator('.filter:has-text("Not paid")').click();
    expect(
      (await card2().locator('.chip').innerText()).includes('pick a courier'),
      'the label does not say pick a courier',
    );
    expect((await card2().locator('input').count()) === 0, 'the shop can still type its own delivery fee');
    await card2().locator('button:has-text("Get courier prices")').click();
    await card2().locator('.courier-choice').first().waitFor();
    expect((await card2().locator('.courier-choice').count()) === 3, 'not 3 couriers');
    expect(
      (await card2().locator('.courier-choice').first().innerText()).includes('Cheapest'),
      'the cheapest is not marked',
    );
    await card2().locator('.courier-choice:has-text("Dellyman")').click();
    await card2().locator('button:has-text("Confirm with Dellyman")').click();
    await see('confirmed with Dellyman');
    await card2()
      .getByText(/pays ₦[\d,]+ online/)
      .waitFor();
    expect((await card2().locator('button:has-text("Money in")').count()) === 0, 'Money in still shows');
  },
);

await step(
  'the customer pays online only: one short service fee line, no totals box, no transfer details, and the order is paid at once',
  async () => {
    await as('Customer');
    await tab('Orders').click();
    await p.locator(`a:has-text("${code2}")`).click();
    await see('Delivered by Dellyman with ShopDesk Delivery');
    const page = await text();
    expect(!/service fee|card fee/i.test(page), 'a fee line shows: the customer sees one total');
    expect(!/Total so far|\bTotal\b/.test(page), 'the totals box still shows');
    expect(
      !/card fee|ShopDesk fee|Pay by|Saved to/.test(page),
      'the long fee text, pay-by line or saved line still shows',
    );
    expect((await p.locator('text=Account number').count()) === 0, 'transfer details still show');
    expect((await p.locator('button:has-text("sent the money")').count()) === 0, "I've sent the money still shows");
    await pause(500);
    // paid online only: bank app or card, never straight to the shop
    const ways = await p.locator('.pay-ways .choice strong').allInnerTexts();
    expect(ways.join() === 'Bank transfer,Card', 'the ways to pay are ' + ways.join());
    await p.locator('.pay-ways .choice:has-text("Card")').click();
    expect(
      /^Pay ₦[\d,]+$/.test(await p.locator('.pay-online > button.btn').innerText()),
      'the pay button is not one total',
    );
    await p.locator('.pay-online > button.btn').click();
    expect(
      (await p.locator('.demo-checkout .dp-ways').innerText()).replace(/\s+/g, ' ').trim() === 'Card',
      'card does not open on card only',
    );
    await p.locator('.demo-checkout .dp-pay').click();
    await p.locator('.paid-done h2:text-is("Payment successful")').waitFor();
    await p.locator('.paid-done button:has-text("View order")').click();
    await p.locator('h2:text-is("Paid · being packed")').waitFor();
  },
);

await step('the shop packs it and books the courier (no own rider)', async () => {
  await as('Shop owner');
  await nav('Orders');
  await p.locator('.filter:has-text("To send")').click();
  const c = card2();
  await c.waitFor();
  expect((await c.locator('.chip').innerText()).includes('pack and book'), 'the label does not say pack and book');
  expect((await c.locator('button:has-text("Hand to rider")').count()) === 0, 'Hand to rider still shows');
  expect((await c.locator('button:has-text("own rider")').count()) === 0, 'Use my own rider still shows');
  const ticks = c.locator('label:has-text("Packed")');
  for (let i = 0; i < (await ticks.count()); i++) await ticks.nth(i).click();
  expect((await c.innerText()).includes('Delivery is already paid'), 'the booking slip does not say delivery is paid');
  await c.locator('button:has-text("See couriers")').click();
  await c.locator('.courier-choice:has-text("Dellyman")').click();
  await c.locator('button:has-text("Book Dellyman")').click();
  await see('Dellyman is coming to pick up');
  await c.locator('.ship-status:has-text("Dellyman is coming to pick it up")').waitFor();
});

await step(
  'the delivery moves on by itself; the customer sees the courier steps in one Progress list, until it is delivered',
  async () => {
    const reopenCard = async () => {
      await nav('Sales');
      await nav('Orders');
      await p.locator('.filter:has-text("To send")').click();
    };
    await pause(6200);
    await reopenCard();
    const c = card2();
    await c.locator('.ship-status:has-text("Picked up")').waitFor();
    expect((await c.locator('.ship').innerText()).includes('Musa Bello'), 'the rider is not shown');
    expect((await c.locator('.ship button:has-text("Refresh")').count()) === 0, 'Refresh still shows');
    await as('Customer');
    await tab('Orders').click();
    await pause(6200);
    await p.locator(`a:has-text("${code2}")`).click();
    await p.locator('.timeline li.done:has-text("On the way")').waitFor();
    await p
      .locator('.timeline li.done .step-box:has-text("Musa Bello")')
      .waitFor({ timeout: 4000 })
      .catch(async () => {
        throw new Error(
          'the rider is not inside the latest step: ' +
            (await p.locator('.timeline').innerText()).replace(/\s+/g, ' ') +
            ' | status: ' +
            (await p.locator('h2').first().innerText()),
        );
      });
    expect((await p.locator('text=Tracking code').count()) === 0, 'the tracking code still shows');
    expect(
      (await p.locator('.timeline li:has-text("With the rider")').count()) === 0,
      'the old rider step still shows next to the courier steps',
    );
    await pause(6200);
    await p.locator('.back-btn').click();
    await p.locator(`a:has-text("${code2}")`).click();
    await p.locator('.timeline li.done:has-text("Delivered")').waitFor();
  },
);

await step('with ShopDesk Delivery on, the Shop tab has the pickup address and Pay online', async () => {
  await as('Shop owner');
  await nav('Shop');
  await see('ShopDesk Delivery');
  expect((await p.locator('#pickup').inputValue()).includes('Herbert Macaulay'), 'the pickup address is not shown');
  await see('Customers pay online');
});

// ---------------- then switched off: shops use their own riders and customers pay by transfer, as today ----------------
// ---------------- customer: shop, sizes, cart, checkout ----------------
await step('the shop page lists products with prices', async () => {
  await as('Customer');
  await patch((S) => {
    S.money_off = true;
  });
  await p.locator('.pcard').first().waitFor();
  expect((await p.locator('.pcard').count()) >= 5, 'fewer than 5 products shown');
  expect(/₦\d/.test(await text()), 'no prices shown');
});

await step('a product with sizes opens the size picker, and tapping a size row adds it', async () => {
  await p.locator('.pcard:has(.pname:text-is("Hair growth oil")) button[data-inc]').click();
  const row = p.locator('.optpick li').nth(1);
  await row.waitFor();
  await row.locator('strong').click();
  expect((await row.locator('.qty').innerText()).trim() === '1', 'tapping the row did not add one');
  const box = await p.locator('.modal.sheet').boundingBox();
  expect(box.x >= 0 && box.x + box.width <= 390, 'the size picker is wider than the screen');
  await p.locator('.sheet button:has-text("Done")').click();
});

await step(
  "a product with a description has Details: its sheet shows a bigger photo and the shop's words, and search finds it by them",
  async () => {
    const c = p.locator('.pcard:has(.pname:text-is("Glow serum, 30ml"))');
    await c.locator('button.optnames:text-is("Details")').click();
    await p.locator('.modal.sheet .sheet-photo').waitFor();
    expect((await p.locator('.modal.sheet .about').innerText()).includes('niacinamide'), 'the description is missing');
    const box = await p.locator('.modal.sheet').boundingBox();
    expect(box.x >= 0 && box.x + box.width <= 390, 'the sheet is wider than the screen');
    await p.locator('.sheet button:has-text("Done")').click();
    await p.locator('.modal.sheet').waitFor({ state: 'detached' });
    expect(
      (await p.locator('.pcard:has(.pname:text-is("Black soap, 500g")) button.optnames').count()) === 0,
      'Details shows on a product without a description',
    );
    await p.locator('#shopSearch').fill('niacinamide');
    await p.locator('.pcard').first().waitFor();
    const names = await p.locator('.pcard .pname').allInnerTexts();
    expect(
      names.length === 1 && names[0].includes('Glow serum'),
      'searching the description found ' + names.join(', '),
    );
    await p.locator('#shopSearch').fill('');
    await p.locator('#shopSearch').blur();
  },
);

await step('adding a second product puts 2 on the Cart tab', async () => {
  await p.locator('.pcard:not(:has(.pname:text-is("Hair growth oil"))) button[data-inc]').first().click();
  await tab('Cart')
    .locator('.badge:text-is("2")')
    .waitFor()
    .catch(async () => {
      throw new Error('the Cart tab shows ' + (await tab('Cart').innerText()).replace(/\s+/g, ' ') + ', not 2');
    });
  expect((await tab('Shops').getAttribute('aria-current')) === 'page', 'the Shops tab is not marked as open');
});

await step(
  'the Cart tab opens the cart page; checkout has no tabs and its back arrow returns to the cart',
  async () => {
    await tab('Cart').click();
    await see('Your cart');
    expect((await p.locator('.cart-line').count()) === 2, 'the cart page does not list 2 lines');
    await p.locator('button:has-text("Checkout")').click();
    await see('Place order');
    expect((await p.locator('nav.tabs').count()) === 0, 'the tab bar shows on checkout');
    await p.locator('.back-btn').click();
    await see('Your cart');
    await p.locator('button:has-text("Checkout")').click();
    await see('Place order');
  },
);

await step('the Shops tab keeps the shop, with what is in its cart at the top', async () => {
  await p.locator('.back-btn').click();
  await see('Your cart');
  await tab('Shops').click();
  await see('Pick up where you left off');
  expect((await p.locator('.shoplist').innerText()).includes("Bimpe's Beauty Store"), 'the shop is not listed');
  expect(
    (await p.locator('.shop-state.cart').first().innerText()).includes('2 in your cart'),
    'the cart line is missing',
  );
  await p.locator('.resume a:has-text("View cart")').click();
  await see('Your cart');
  await p.locator('button:has-text("Checkout")').click();
  await see('Place order');
});

await step(
  'checkout offers the saved addresses to pick from; a new address reads its area; Change picks another area',
  async () => {
    await p.locator('.co-addr .linkbtn:has-text("Change")').click();
    await p.locator('.addr-pick').waitFor();
    expect((await p.locator('.addr-pick li').count()) >= 2, 'the saved addresses are not offered');
    await p.locator('.addr-pick button:has-text("14 Admiralty Way")').click();
    await p.locator('.addr-pick').waitFor({ state: 'detached' });
    expect((await p.locator('.co-addr').innerText()).includes('14 Admiralty Way'), 'the picked address is not used');
    await p.locator('.co-addr .linkbtn:has-text("Change")').click();
    await p.locator('.modal.sheet button:has-text("Use a new address")').click();
    await p.locator('#cAddr').fill('4 Admiralty Way, Lekki Phase 1');
    expect(
      (await p.locator('.area-line').innerText()).includes('Lekki Phase 1'),
      'the area was not read from the address',
    );
    await p.locator('.area-line .linkbtn').click();
    await p.locator('.area-sheet input[type=search]').fill('yab');
    await p.locator('.area-row:has-text("Yaba")').click();
    await p.locator('.area-sheet').waitFor({ state: 'detached' });
    expect((await p.locator('.area-line').innerText()).includes('Yaba'), 'the picked area is not shown');
    await p.locator('#cMark').fill('beside Access Bank');
  },
);

await step('placing an order shows the order code and waits for the shop', async () => {
  await p.locator('button.choice').first().click();
  await p.locator('button:has-text("Place order")').click();
  await see('Waiting for the shop');
  code = (await text()).match(/Order ([A-Z]{2,4}-\d+)/)[1];
});

await step("the shop's name at the top goes back to the shop", async () => {
  await p.locator('a.brand').click();
  await p.locator('.pcard').first().waitFor();
  expect(
    (await p.locator('.page-foot').innerText()).includes('Report this shop'),
    'Report this shop is not in the footer',
  );
});

// ---------------- shop owner: confirm ----------------
await step('the shop owner sees the new order and confirms it with a delivery fee', async () => {
  await as('Shop owner');
  await nav('Orders');
  await p.locator('.filter:has-text("Not paid")').click();
  await card().waitFor();
  await card().locator('input').first().fill('1500');
  await card().locator('button:has-text("Confirm order")').click();
  await see('confirmed');
});

// ---------------- customer: pay ----------------
await step('the customer sees the total and says they have paid', async () => {
  await as('Customer');
  await tab('Orders').click();
  await p.locator(`a:has-text("${code}")`).click();
  await p.locator('.pay-ways .choice:has-text("Direct to shop")').click();
  await see('Account number');
  await p.locator('button:has-text("sent the money")').click();
  await see('The shop is told');
});

// ---------------- shop owner: money in, pack, rider ----------------
await step('the shop owner marks the money in', async () => {
  await as('Shop owner');
  await nav('Orders');
  await p.locator('.filter:has-text("Not paid")').click();
  await card().locator('button:has-text("Money in")').click();
  await see('Paid');
});

await step('the shop owner packs the order and hands it to a rider', async () => {
  await p.locator('.filter:has-text("To send")').click();
  const c = card();
  await c.waitFor();
  const ticks = c.locator('label:has-text("Packed")');
  for (let i = 0; i < (await ticks.count()); i++) await ticks.nth(i).click();
  await c.locator('button:has-text("Hand to rider")').first().click();
  await c.getByLabel("Rider's name").fill('Kola Ade');
  await c.getByLabel("Rider's phone number").fill('08031234567');
  await c.locator('button:has-text("Hand to rider")').last().click();
  await see('is with Kola Ade');
});

await step(
  'the shop sends the rider a tracking link; the rider page shows the job and shares their location',
  async () => {
    const c = card();
    await c.locator('.rider-live button:has-text("Open rider page")').click();
    await see('Delivery for');
    await see('Share my location');
    await p.context().grantPermissions(['geolocation']);
    await p.context().setGeolocation({ latitude: 6.5, longitude: 3.4 });
    await p.locator('button:has-text("Share my location")').click();
    await see('Sharing your location');
  },
);

// ---------------- customer: delivered ----------------
await step('the customer sees the rider and confirms delivery', async () => {
  await as('Customer');
  await tab('Orders').click();
  await p.locator(`a:has-text("${code}")`).click();
  await p.locator('.timeline li:has-text("On the way") .step-box:has-text("Kola Ade")').waitFor();
  await p.locator('.timeline li:has-text("On the way") .livemap .livemap-pin.rider').waitFor();
  expect((await p.locator('.chat-toggle').innerText()).includes('Open') === false, 'Open still shows beside the chat');
  expect((await p.locator('.live-line').innerText()).includes('Live location'), 'the live line is missing');
  await pause(500); // the page finishes sliding in; a tap during the slide is lost
  await p.locator('.timeline li:has-text("Delivered") button:has-text("I got everything")').click();
  await p.locator('h2:text-is("Delivered")').waitFor();
});

await step('once delivered, the customer is asked to rate the shop', async () => {
  await p.locator('.rate-sheet').waitFor();
  await p.locator('.rate-sheet .star-pick button').nth(4).click();
  await p.locator('#rateText').fill('Neat packing and fast delivery.');
  await p.locator('.rate-sheet button:has-text("Post rating")').click();
  await p.locator('.rate-sheet').waitFor({ state: 'detached' });
  await see('You rated');
  expect((await p.locator('.rate-card').innerText()).includes('Neat packing'), 'the comment is not shown');
});

await step(
  'the paid order has a receipt: it shows the code, the lines and the total, and saves as a picture',
  async () => {
    await p.locator('button.rc-link:text-is("Receipt")').click();
    await p.locator('.receipt .rc-total').waitFor();
    const r = (await p.locator('.receipt').innerText()).replace(/\s+/g, ' ');
    expect(r.includes(code), 'the order code is missing');
    expect(r.includes('Total paid') && /₦\d/.test(r), 'the total is missing');
    expect(r.includes('confirmed by'), 'how it was paid is missing');
    const [dl] = await Promise.all([
      p.waitForEvent('download'),
      p.locator('.modal.sheet button:has-text("Save as picture")').click(),
    ]);
    expect(dl.suggestedFilename() === `Receipt ${code}.png`, 'the file is called ' + dl.suggestedFilename());
    const png = fs.readFileSync(await dl.path());
    expect(png.length > 20000 && png.slice(1, 4).toString() === 'PNG', 'the picture is empty or not a PNG');
    fs.copyFileSync(await dl.path(), path.join(out, 'receipt.png'));
    await p.locator('.modal.sheet button:has-text("Close")').click();
    await p.locator('.receipt').waitFor({ state: 'detached' });
  },
);

await step(
  "the order page's back arrow goes to My orders; the Account tab shows who is signed in, and Profile details",
  async () => {
    await p.locator('.back-btn').click();
    await see('Order history');
    const letter = (await tab('Account').locator('.tab-letter').innerText()).trim();
    await tab('Account').click();
    await see('Personal');
    const email = (await p.locator('.profile').innerText())
      .split('\n')
      .map((x) => x.trim())
      .find((x) => x.includes('@'));
    expect(!!email, 'no email on the Account page');
    expect(letter === email[0].toUpperCase(), `the badge shows "${letter}", not the first letter of ${email}`);
    expect(
      (await p.locator('.menu-row:has-text("Addresses") .mc').innerText()).trim() !== '0',
      'Addresses shows no count',
    );
    await p.locator('.menu-row:has-text("Profile details")').click();
    await see('Your details');
    await see('You sign in with this.');
    expect((await p.locator('.signin-email strong').innerText()).trim() === email, 'the sign-in email is not shown');
    expect((await p.locator('.menu-row:has-text("Sign out")').count()) === 1, 'no Sign out on Profile details');
    await p.locator('.back-btn').click();
    await see('Personal');
    await tab('Orders').click();
    await see('Order history');
  },
);

await step('Order history: Buy again puts a past item back in the cart, and Past orders filter by status', async () => {
  expect((await p.locator('.seg button:has-text("Carts")').count()) === 0, 'My orders still has a Carts tab');
  await p.locator('a.hist-row:has-text("Order history")').click();
  await p.locator('.again').first().waitFor();
  const first = p.locator('.again-item').first();
  await first.locator('button.add').click();
  await see('in your cart at');
  expect((await first.locator('button.add').innerText()).trim() === '1', 'the + does not show 1 in the cart');
  await p.locator('.seg button:has-text("Past orders")').click();
  await p.locator('.orow').first().waitFor();
  const all = await p.locator('.orow').count();
  await p.locator('.pick select[aria-label="Status"]').selectOption('cancelled');
  await pause(200);
  expect((await p.locator('.orow').count()) < all, 'the status filter did not narrow the list');
  await p.locator('.pick select[aria-label="Status"]').selectOption('all');
  await p.locator('.back-btn').click();
  await see('Order history');
});

await step(
  'the Cart tab opens the one cart straight away; with carts in two shops it opens Your carts, where each can be emptied',
  async () => {
    await tab('Cart').click();
    await p.locator('button:has-text("Checkout")').waitFor();
    expect((await tab('Cart').getAttribute('aria-current')) === 'page', 'the Cart tab is not marked as open');
    // a second shop's cart, as if they had added something there too
    const other = await p.evaluate((key) => {
      const S = JSON.parse(localStorage.getItem(key));
      const mine = Object.keys(localStorage)
        .filter((k) => k.startsWith('shopdesk-cart:'))
        .map((k) => k.slice(14));
      const shop = S.shops.find(
        (s) => !mine.includes(s.slug) && S.products.some((x) => x.shop_id === s.id && x.active && x.stock > 0),
      );
      const prod = S.products.find(
        (x) =>
          x.shop_id === shop.id && x.active && x.stock > 0 && !S.product_options.some((o) => o.product_id === x.id),
      );
      localStorage.setItem('shopdesk-cart:' + shop.slug, JSON.stringify({ items: { [prod.id]: 2 }, at: Date.now() }));
      window.dispatchEvent(new Event('shopdesk-cart'));
      return { name: shop.name, product: prod.name };
    }, KEY);
    await tab('Cart').locator('.badge:text-is("3")').waitFor();
    await tab('Cart').click();
    await see('Your carts');
    await p.locator('.cart-card .cart-thumbs').nth(1).waitFor();
    expect((await p.locator('.cart-card').count()) === 2, 'Your carts does not show both carts');
    expect((await p.locator('.cart-card').first().innerText()).includes(other.name), 'the newest cart is not first');
    await p.locator('.cart-card button:has-text("Remove")').first().click();
    await p.locator('.cart-card button:has-text("Empty it")').first().click();
    await pause(200);
    expect((await p.locator('.cart-card').count()) === 1, 'the cart was not emptied');
    await p.locator('.cart-card button:has-text("Remove")').first().click();
    await p.locator('.cart-card button:has-text("Empty it")').first().click();
    await see('Your cart is empty');
    expect((await tab('Cart').locator('.badge').count()) === 0, 'the Cart tab still shows a number');
  },
);

await step(
  'Help is a tab: a recent delivered order can be reported from there, and the common questions open',
  async () => {
    await tab('Account').click();
    await see('Personal');
    expect((await p.locator('.menu-row:has-text("Help")').count()) === 0, 'Account still has a Help row');
    await tab('Help').click();
    await see('How can we help?');
    expect((await tab('Help').getAttribute('aria-current')) === 'page', 'the Help tab is not marked as open');
    await p.locator('.faq summary').first().click();
    expect(
      (await p.locator('.faq details[open] p').innerText()).includes('only to the account shown on your order'),
      'the answer did not open',
    );
    await p.locator('.help-order').first().waitFor();
    const claim = p.locator('.help-order .claim').first();
    const words = await claim.innerText();
    expect(/Report a problem|See it/.test(words), 'no report link on a recent order');
    if (words.includes('Report a problem')) {
      await claim.click();
      await p.locator('h2:text-is("Report a problem")').waitFor();
      await p.locator('.back-btn').click();
    }
  },
);

await step(
  'Account → Addresses lists the saved addresses (with the one used at checkout); they can be added, changed and removed',
  async () => {
    await tab('Account').click();
    await p.locator('.menu-row:has-text("Addresses")').click();
    await p.locator('.addr-list').waitFor();
    const list = () => p.locator('.addr-list').innerText();
    expect((await list()).includes('4 Admiralty Way'), 'the address used at checkout was not saved');
    const before = await p.locator('.addr-list li').count();
    await p.locator('.addr-list li:has-text("14 Admiralty Way") button[aria-label^="Edit"]').click();
    await p.locator('.addr-list li.editing button:has-text("Remove")').click();
    await pause(300);
    expect((await p.locator('.addr-list li').count()) === before - 1, 'the address was not removed');
    await p.locator('button.addr-add').click();
    await p.locator('#newAddr').fill('Block C, Unilag Staff Quarters, Akoka, Yaba');
    await p.locator('button:has-text("Save address")').click();
    await pause(300);
    expect((await list()).includes('Unilag Staff Quarters'), 'the new address was not added');
    await p.locator('.addr-list li:has-text("Unilag Staff Quarters") button[aria-label^="Edit"]').click();
    await p.locator('#newAddr').fill('Block D, Unilag Staff Quarters, Akoka, Yaba');
    await p.locator('button:has-text("Save changes")').click();
    await pause(300);
    expect((await list()).includes('Block D, Unilag'), 'the address was not changed');
    expect(!(await list()).includes('Block C, Unilag'), 'the old address is still there');
    await p.locator('.back-btn').click();
    await see('Personal');
    await tab('Orders').click();
    await see('Order history');
  },
);

await step(
  'Account → Legal opens the Terms of Use and the prohibited items; Help has questions for shops too',
  async () => {
    await tab('Account').click();
    await p.locator('.menu-row:has-text("Legal")').click();
    await p.locator('.menu-row:has-text("Terms of Use")').click();
    await see('About these terms');
    await see('ShopDesk Technologies Limited');
    await p.locator('.back-btn').click();
    await p.locator('.menu-row:has-text("Prohibited items")').click();
    await p.locator('.faq summary:has-text("Weapons")').click();
    await see('Guns, ammunition');
    await p.locator('.back-btn').click();
    await see('Shop and customer rules');
    await p.locator('.back-btn').click();
    await see('Personal');
    await tab('Help').click();
    await p.locator('.faq-who button:has-text("Shops")').click();
    await see('How do I start selling?');
    await p.locator('.faq-who button:has-text("Buyers")').click();
    await see('How do I pay?');
    await tab('Orders').click();
  },
);

const theme = () => p.evaluate(() => document.documentElement.getAttribute('data-theme'));
const preferences = async () => {
  await tab('Account').click();
  await p.locator('.menu-row:has-text("Preferences")').click();
  await see('Appearance');
};
await step(
  'the app opens in light; Account → Preferences switches it to Dark, Same as phone and back to Light',
  async () => {
    expect((await theme()) === 'light', 'did not open in light');
    await preferences();
    await p.locator('.seg.wide button:has-text("Dark")').click();
    expect((await theme()) === 'dark', 'Dark did not switch');
    const bg = await p.evaluate(() => getComputedStyle(document.body).backgroundColor);
    expect(bg === 'rgb(13, 14, 16)', 'the page is not dark: ' + bg);
    await p.reload();
    await p.locator('.demo-bar').waitFor();
    expect((await theme()) === 'dark', 'Dark was not kept after a reload');
    await preferences();
    await p.locator('.seg.wide button:has-text("Same as phone")').click();
    expect((await theme()) === 'light', 'Same as phone should follow the (light) test phone');
    await p.emulateMedia({ colorScheme: 'dark' });
    await pause(200);
    expect((await theme()) === 'dark', 'Same as phone did not follow the phone switching to dark');
    await p.emulateMedia({ colorScheme: 'light' });
    await p.locator('.seg.wide button:has-text("Light")').click();
    expect((await theme()) === 'light', 'Light did not switch back');
    await tab('Orders').click();
  },
);

// ---------------- shop owner: products ----------------
const NAME = 'Test serum';
await step('the shop owner adds a product with two sizes', async () => {
  await as('Shop owner');
  await nav('Stock');
  await p.locator('button:has-text("Add a product")').click();
  await p.setInputFiles('#pPhoto-new', photo);
  await p.locator('#pName-new').fill(NAME);
  await p.locator('button.choice:has-text("Different sizes or colours")').click();
  const rows = [
    ['30ml', '9500', '6'],
    ['50ml', '14000', '4'],
  ];
  for (let i = 0; i < rows.length; i++) {
    const r = p.locator('.optrow').nth(i).locator('input');
    await r.nth(0).fill(rows[i][0]);
    await r.nth(1).fill(rows[i][1]);
    await r.nth(3).fill(rows[i][2]);
  }
  await p.locator('button:has-text("Add product")').click();
  await see(`${NAME} added`);
  await p.locator(`section.card:has(strong:text-is("${NAME}"))`).waitFor();
});

await step('the shop owner edits the product', async () => {
  const c = p.locator(`section.card:has(strong:text-is("${NAME}"))`);
  await c.locator('button:has-text("Edit")').click();
  const name = p.locator('input[id^="pName-"]').first();
  await name.fill(NAME + ' 2');
  await p.locator('button:has-text("Save changes")').click();
  await see(`${NAME} 2 saved`);
});

await step('the shop owner deletes the product', async () => {
  const c = p.locator(`section.card:has(strong:text-is("${NAME} 2"))`);
  await c.locator('button:has-text("Delete")').click();
  await c.locator('.confirm-del button:has-text("Delete for good")').click();
  await see(`${NAME} 2 deleted`);
  await p
    .locator(`section.card:has(strong:text-is("${NAME} 2"))`)
    .waitFor({ state: 'detached' })
    .catch(() => {
      throw new Error('the product is still listed');
    });
});

await step(
  'the shop owner adds a description to a product added long ago, and it stays when edited again',
  async () => {
    const c = p.locator('section.card:has(strong:text-is("Black soap, 500g"))');
    await c.locator('button:has-text("Edit")').click();
    await p.locator('button.add-desc').click();
    await p.locator('textarea[id^="pDesc-"]').fill('Made with plantain ash and palm kernel oil. Good for oily skin.');
    await p.locator('button:has-text("Save changes")').click();
    await see('Black soap, 500g saved');
    await pause(800); // the list reloads with the saved product
    await c.locator('button:has-text("Edit")').click();
    expect(
      (await p.locator('textarea[id^="pDesc-"]').inputValue()).includes('plantain'),
      'the description was not kept',
    );
    await p.locator('section.card.boxed button:has-text("Cancel")').first().click();
  },
);

await step('the shop sees a receipt on a paid order, and "ShopDesk reminded them" on an unpaid one', async () => {
  await nav('Orders');
  await p.locator('button:has-text("Not paid")').first().click();
  await p.locator('article.card:has-text("ShopDesk reminded them")').first().waitFor();
  await p.locator('button:has-text("To send")').first().click();
  const paid = p.locator('article.card:has(button.rc-link)').first();
  await paid.locator('button.rc-link').click();
  await p.locator('.receipt .rc-total').waitFor();
  const r = (await p.locator('.receipt').innerText()).replace(/\s+/g, ' ');
  expect(r.includes("Bimpe's Beauty Store") && r.includes('Total paid'), 'the receipt is missing the shop or total');
  await p.locator('.modal.sheet button:has-text("Close")').click();
  await p.locator('.receipt').waitFor({ state: 'detached' });
});

await step('the Sales page shows the goal, where the money stands and what to do today', async () => {
  await nav('Sales');
  await p.locator('.filter:has-text("This month")').click();
  await p.locator('.goal .ring').waitFor();
  await see('Where the money stands');
  await see('Do this today');
  expect(/₦/.test(await p.locator('.stmt-row.total').innerText()), 'no money left line');
});

await step('the Full report opens its sheets, sorts a column and downloads the Excel file', async () => {
  await p.locator('button:has-text("Full report")').click();
  await p.locator('.report').waitFor();
  await p.locator('.report-tabs .filter:has-text("Products")').click();
  await p.locator('.rt th button:has-text("Sold")').first().click();
  expect((await p.locator('.rt tfoot').innerText()).startsWith('Total'), 'no total line');
  const file = p.waitForEvent('download');
  await p.locator('.report-top button:has-text("Excel")').click();
  const d = await file;
  const saved = path.join(out, 'report.xlsx');
  await d.saveAs(saved);
  const head = fs.readFileSync(saved).subarray(0, 2).toString();
  expect(head === 'PK' && fs.statSync(saved).size > 20000, 'the Excel file is missing or empty');
  fs.rmSync(saved);
  await p.locator('.back-btn').click();
  await p.locator('.report').waitFor({ state: 'detached' });
});

await step('a regular can be messaged inside ShopDesk, not on WhatsApp', async () => {
  await p.locator('button:has-text("Full report")').click();
  await p.locator('.report-tabs .filter:has-text("Customers")').click();
  expect(!(await p.locator('.report a[href*="wa.me"]').count()), 'a WhatsApp link is still there');
  await p.locator('.rt .send-btn:has-text("Message"):not([disabled])').first().click();
  await p.locator('.compose textarea').waitFor();
  await p.locator('.compose button:has-text("Send in ShopDesk")').click();
  await see('in ShopDesk');
  await p.locator('.back-btn').click();
  await p.locator('.report').waitFor({ state: 'detached' });
});

await step('the monthly reports list opens a month, and the month-end alert opens that report', async () => {
  await p.locator('.month-row').nth(1).click();
  await p.locator('.report').waitFor();
  expect(/1 \w+ \d+ – \d+ \w+/.test(await p.locator('.report-title .sub').innerText()), 'no month dates');
  await p.locator('.back-btn').click();
  await p.evaluate(() => window.__demo.monthEndAlert());
  await p.locator('.toast:has-text("report is ready") button:has-text("Open")').click();
  await p.locator('.report').waitFor();
  await p.locator('.back-btn').click();
});

await step('a shop that notes no spending sees no money out or "left"; the first entry brings them', async () => {
  await patch((S) => {
    S.money_out = [];
  }, '/');
  await nav('Sales');
  await p.locator('.filter:has-text("This month")').click();
  await p.locator('.stmt').waitFor();
  expect(!(await p.locator('.stmt').innerText()).includes('Left'), '"Left" shows with no money out');
  await p.locator('.track-out').click();
  await p.locator('#outAmount').fill('9000');
  await p.locator('.sheet button:has-text("Add money out")').click();
  await see('₦9,000 money out added');
  await p.locator('.stmt-row.total:has-text("Left")').waitFor();
});

await step('money out can be added, and shows in the Full report', async () => {
  await p.locator('button:has-text("+ Add money out")').first().click();
  await p.locator('#outAmount').fill('12500');
  await p.locator('.kinds .filter:has-text("Packaging")').click();
  await p.locator('.sheet button:has-text("Add money out")').click();
  await see('₦12,500 money out added');
  await p.locator('button:has-text("Full report")').click();
  await p.locator('.report-tabs .filter:has-text("Money out")').click();
  await see('Packaging');
  await p.locator('.back-btn').click();
});

await step('the Shop tab has Appearance too', async () => {
  await nav('Shop');
  await see('Appearance');
  await p.locator('.seg.wide button:has-text("Dark")').click();
  expect((await theme()) === 'dark', 'Dark did not switch on the Shop tab');
  await p.locator('.seg.wide button:has-text("Light")').click();
  expect((await theme()) === 'light', 'Light did not switch back on the Shop tab');
});

await step(
  'while Pay online and ShopDesk Delivery are off, the Shop tab shows them as Coming soon; I want this is kept',
  async () => {
    const soon = p.locator('.card.soon');
    await soon.first().waitFor();
    expect((await soon.count()) === 2, 'there are not 2 Coming soon cards');
    await soon.filter({ hasText: 'ShopDesk Delivery' }).locator('button:has-text("I want this")').click();
    await soon.filter({ hasText: 'ShopDesk Delivery' }).locator('.soon-ok').waitFor();
    await nav('Sales');
    await nav('Shop');
    await soon.filter({ hasText: 'ShopDesk Delivery' }).locator('.soon-ok').waitFor();
    expect(
      (await soon.filter({ hasText: 'Customers pay online' }).locator('button:has-text("I want this")').count()) === 1,
      'Pay online lost its button',
    );
  },
);

await step(
  'the shop messages ShopDesk inside the app: a full-screen chat that keeps the message, opens links, copies a message, sends a short video (not one over 20 seconds), and shows no names',
  async () => {
    await p.locator('.desk-row:has-text("Message ShopDesk")').click();
    const sheet = p.locator('.desk-sheet');
    await sheet.waitFor();
    const box = await sheet.boundingBox();
    expect(box.width >= 389 && box.height >= 800, 'the chat does not fill the phone screen');
    await sheet.locator('.msg.theirs:has-text("Welcome to ShopDesk")').waitFor();
    await sheet.locator('textarea').fill('Hi, when does delivery start?');
    await sheet.locator('button.cmp-send').click();
    await sheet.locator('.msg.mine:has-text("when does delivery start")').waitFor();
    await sheet.locator('.msg.mine:not(.pending)').first().waitFor();
    await sheet.locator('textarea').fill('My page is shopdesk.com.ng/bimpes-beauty.');
    await sheet.locator('button.cmp-send').click();
    const link = sheet.locator('.msg.mine .msg-link').last();
    await link.waitFor();
    expect(
      (await link.getAttribute('href')) === 'https://shopdesk.com.ng/bimpes-beauty',
      'the link in the message does not open the shop page',
    );
    await p.context().grantPermissions(['clipboard-read', 'clipboard-write']);
    await sheet.locator('.msg.theirs:has-text("Welcome to ShopDesk") p').click();
    await sheet.locator('.msg-acts .msg-act:has-text("Copy")').click();
    await sheet.locator('.msg-act:has-text("Copied")').waitFor();
    await sheet.locator('.cmp-btn').click();
    const media = p.locator('.media-sheet');
    await media.waitFor();
    expect(
      (await media.locator('.media-tile').allInnerTexts()).join('|') === 'Camera|Video|Photos',
      'the Camera, Video and Photos choices are missing',
    );
    await media.locator('.media-tile:has-text("Photos") input').setInputFiles(longVideo);
    await media.waitFor({ state: 'detached' });
    await sheet.locator('.err:has-text("up to 20 seconds")').waitFor();
    expect((await sheet.locator('video.chat-video').count()) === 0, 'a video over 20 seconds was sent');
    await sheet.locator('.cmp-btn').click();
    await p.locator('.media-sheet .media-tile:has-text("Photos") input').setInputFiles(video);
    await sheet.locator('.msg.mine:not(.pending) video.chat-video').waitFor();
    await sheet.locator('.back-btn').click();
    await sheet.waitFor({ state: 'detached' });
    await p.locator('.desk-row').click();
    await p.locator('.desk-sheet .msg.mine:has-text("when does delivery start")').waitFor();
    await p.locator('.desk-sheet .msg.mine video.chat-video').waitFor();
    await p.locator('.desk-sheet .back-btn').click();
  },
);

// ---------------- a shop owner buys from another shop with the same account ----------------
await step(
  'a shop owner buys from another shop with the same account: Buy from other shops, My shop tab, an order at Pack Pro, and Your buying in Sales',
  async () => {
    await nav('Shop');
    await p.locator('.buy-row').click();
    await tab('My shop').waitFor();
    expect((await tab('Account').count()) === 0, 'a shop owner still has the Account tab');
    await patch(() => {}, '/packpro-lagos');
    await p.locator('.pcard:has(.pname:text-is("Round labels (pack of 100)")) button[data-inc]').click();
    await tab('Cart').click();
    await see('Your cart');
    await p.locator('button:has-text("Checkout")').click();
    await see('Place order');
    expect(!(await text()).includes('This is your shop'), 'Pack Pro says it is her own shop');
    if (await p.locator('#cName').count()) await p.locator('#cName').fill('Bimpe Adeyemi');
    if (await p.locator('#cPhone').count()) await p.locator('#cPhone').fill('08000000000');
    await p.locator('button.choice:has-text("pick it up")').click();
    await p.locator('button:has-text("Place order")').click();
    await see('Waiting for the shop');
    expect(/Order SD-\d{5}/.test(await text()), 'the order has no SD order number');
    await tab('My shop').click();
    await nav('Sales');
    await p
      .locator('button:has-text("This month")')
      .first()
      .click()
      .catch(() => {});
    const buying = p.locator('.card.buying');
    await buying.waitFor();
    expect((await buying.innerText()).includes('Pack Pro Lagos'), 'Your buying does not list Pack Pro');
    expect(/Paid to 1 shop/.test(await buying.innerText()), 'Your buying does not show who was paid');
  },
);

// ---------------- a new shop owner signs up ----------------
await step(
  'a new shop owner can sign up, type a link name with a dash, have the bank and name found from the account number, then send a photo of their ID (no selfie), and only then is the shop sent for approval',
  async () => {
    await patch((S) => {
      S.uid = null;
    }, '/');
    await see('Welcome to ShopDesk');
    await p.locator('.w-choice:has-text("Open my shop")').click();
    await p.locator('#email').fill('newshop@example.com');
    await p.locator('button:has-text("Email me a code")').click();
    await p.locator('#code').pressSequentially('123456');
    await p.locator('#sName').waitFor();
    expect((await p.locator('.su-step').innerText()) === 'Step 1 of 4', 'the steps are not shown');
    await p.locator('.su-foot button:has-text("Continue")').click();
    await p.locator('.su-foot .err:has-text("Pick what you sell")').waitFor();
    await p.locator('.kind:has-text("Fashion")').click();
    await p.locator('#sName').fill('Ada Fabrics');
    await p.locator('#sSells').fill('Fabrics');
    await p.locator('#sWa').fill('8000000000');
    await p.locator('#sLoc').fill('Yaba, Lagos');
    await p.locator('.su-foot button:has-text("Continue")').click();
    await p.locator('#sSlug').waitFor();
    expect((await p.locator('#sSlug').inputValue()) === 'ada-fabrics', 'the link name was not made from the name');
    await p.locator('#sSlug').fill('');
    await p.locator('#sSlug').pressSequentially('ada-fabrics');
    expect(
      (await p.locator('#sSlug').inputValue()) === 'ada-fabrics',
      'the dash in the link name was removed while typing',
    );
    expect((await p.locator('.shop-preview').innerText()).includes('Ada Fabrics'), 'the shop preview is missing');
    await p.locator('.su-foot button:has-text("Continue")').click();
    await p.locator('#sNum').fill('0123456789');
    await p.locator('.su-bank:has-text("ADA OKAFOR"):has-text("GTBank")').waitFor();
    await p.locator('.su-foot button:has-text("Continue")').click();
    await p.locator('.su-foot .err:has-text("shop rules")').waitFor();
    expect(
      !(await p.locator('label.agree').innerText()).includes('real goods'),
      'the rules are repeated in the tick box',
    );
    await p.locator('label.agree input').check();
    await p.locator('.su-foot button:has-text("Continue")').click();
    // step 4: a photo of their ID before the shop goes for approval; nothing else opens until it is sent
    const v = p.locator('.su-page');
    await v.locator('h1:text-is("Verify it’s you")').waitFor();
    expect((await v.locator('.id-name').innerText()).includes('ADA OKAFOR'), 'the bank account name is not shown');
    expect(!(await p.locator('nav >> text=Orders').count()), 'the shop app opened before the ID was sent');
    expect(
      await v.locator('button:has-text("Send my shop for approval")').isDisabled(),
      'it can be sent without photos',
    );
    await v.locator('input[type=file]').first().setInputFiles(photo);
    await v.locator('.id-photo img').waitFor();
    // strict: the name on the ID must be the bank account's names
    await v.locator('#vName').fill('Ada Grace Okafor');
    await v.locator('.err:has-text("isn’t your bank account name, ADA OKAFOR")').waitFor();
    expect(
      await v.locator('button:has-text("Send my shop for approval")').isDisabled(),
      'a name that does not match can be sent',
    );
    await v.locator('#vName').fill('Okafor Ada');
    await v.locator('.su-ok:has-text("Matches your bank account")').waitFor();
    await v.locator('button:has-text("Send my shop for approval")').click();
    await see('Waiting for approval');
  },
);

await step('a new shop has Get started at the top: 0 of 4 done, and Add products opens Stock', async () => {
  await p.locator('.gs-btn').click();
  await see('Get your shop going');
  expect((await p.locator('.gs-count').innerText()).includes('0 of 4'), 'the count is wrong');
  await p.locator('.gs-steps li.now button:has-text("Add products")').click();
  await see('No products yet');
});

await step(
  "someone new on the main page picks I'm a customer, sets up their account, then sees shops near them",
  async () => {
    await patch((S) => {
      S.uid = null;
    }, '/');
    await p.locator('.w-choice:has-text("I\'m a customer")').click();
    await p.locator('#email').fill('newcustomer@example.com');
    await p.locator('button:has-text("Email me a code")').click();
    await p.locator('#code').pressSequentially('123456');
    await p.locator('#suName').fill('Chidi Okeke');
    await p.locator('#suPhone').fill('08031234567');
    await p.locator('.pick-area').click();
    await p.locator('.area-sheet input[type=search]').fill('yab');
    await p.locator('.area-row:has-text("Yaba")').click();
    await p.locator('.area-sheet').waitFor({ state: 'detached' });
    await p.locator('.su-foot button:has-text("Continue")').click();
    await p.locator('h1:text-is("What do you shop for?")').waitFor();
    await p.locator('.su-skip').click();
    await see('Shops near you');
    await see('In Yaba');
    expect((await p.locator('.near-group').first().innerText()).includes('Kemi Wigs'), 'a shop in Yaba is not first');
  },
);

await step('a shop page shows its rating and opens its ratings page, and has a Near you button', async () => {
  await p.goto(url);
  await p.locator('.demo-bar').waitFor();
  await as('Customer');
  await p.locator('.shop-intro').waitFor();
  expect((await p.locator('.rating-chip').innerText()).includes('6 ratings'), 'the rating is not on the shop page');
  await p.locator('.rating-chip').click();
  await see('What customers say');
  await see('Neat packing and fast delivery.');
  expect(
    (await p.locator('.rate-big').innerText()).includes('6 ratings'),
    'the ratings page does not count the new rating',
  );
  await p.locator('.back-btn').click();
  await p.locator('.near-pill').click();
  await see('Shops near you');
});

// ---------------- the note for the shop, discount codes, the sale banner and pay links (update 032) ----------------
let code3 = '';
await step(
  'the shop page shows its sale banner; at checkout a code comes off the total and a note goes to the shop',
  async () => {
    await as('Customer');
    await patch(() => {}, '/bimpes-beauty');
    await p.locator('.sale-banner:has-text("BF15")').waitFor();
    const add = p.locator('.pcard:not(:has(.pname:text-is("Hair growth oil"))) button[data-inc]').first();
    for (let i = 0; i < 4; i++) await add.click();
    await tab('Cart').click();
    await p.locator('button:has-text("Checkout")').click();
    await see('Place order');
    await p.locator('button[role="radio"]:has-text("pick it up")').click();
    await p.locator('button:has-text("Have a discount code?")').click();
    await p.locator('input[aria-label="Discount code"]').fill('nope');
    await p.locator('.co-code button:has-text("Apply")').click();
    await see('doesn’t work in this shop');
    await p.locator('input[aria-label="Discount code"]').fill('bf15');
    await p.locator('.co-code button:has-text("Apply")').click();
    await p.locator('.co-off:has-text("BF15")').waitFor();
    await p.locator('#coNote').fill('Please call when it is ready');
    await p.locator('button[role="radio"]:has-text("Someone else")').click();
    await p.locator('button:has-text("Place order")').click();
    await p.locator('.ask-first button:has-text("Send pay link")').waitFor();
    await p.locator('.ask-first button:has-text("Not now")').click();
    await see('Please call when it is ready');
    await p.locator('.o-off:has-text("BF15")').waitFor();
    code3 = (await text()).match(/Order ([A-Z]{2,4}-\d+)/)[1];
    await as('Shop owner');
    await nav('Orders');
    await p.locator('input[placeholder^="Search"]').fill(code3);
    const c = p.locator(`article.card:has-text("${code3}")`).first();
    await c.locator('.order-note:has-text("Please call when it is ready")').waitFor();
    await c.locator('.order-off:has-text("BF15")').waitFor();
  },
);

await step(
  'the customer asks someone to pay: the pay link shows the items and amount, not their details, and pays online',
  async () => {
    await as('Customer');
    await tab('Orders').click();
    await p.locator(`a:has-text("${code3}")`).click();
    await p.locator('button.ask-pay:has-text("Ask someone to pay")').waitFor();
    const pay = await p.evaluate(
      ([key, code]) => {
        const S = JSON.parse(localStorage.getItem(key));
        const o = S.orders.find((x) => Number(String(code).split('-').pop()) === x.id);
        return { token: o.pay_token, name: o.customer_name, phone: o.customer_phone };
      },
      [KEY, code3],
    );
    expect(!!pay.token, 'the order has no pay link');
    await patch((S) => {
      S.money_off = false;
    }, '/pay/' + pay.token);
    await see('Payment request');
    const page = await text();
    expect(!page.includes(pay.phone) && !page.includes(pay.name), 'the pay link shows the customer details');
    expect((await p.locator('input[type="email"]').count()) === 0, 'the pay link asks for an email');
    expect(
      (await p.locator('.pay-ways .choice[aria-checked="true"] strong').innerText()) === 'Card',
      'the way used last is not picked',
    );
    expect((await p.locator('text=Account number').count()) === 0, 'the shop account shows while paying online');
    await p.locator('.pay-ways .choice:has-text("Direct to shop")').click();
    await p.locator('text=Account number').waitFor();
    expect((await p.locator('.pl-pay > button.btn').count()) === 0, 'the online pay button still shows');
    await p.locator('.pay-ways .choice:has-text("Bank transfer")').click();
    await p.locator('.pl-pay > button.btn').click();
    expect(
      (await p.locator('.demo-checkout .dp-ways').innerText()).trim() === 'Transfer',
      'the bank app does not open on transfer',
    );
    await p.locator('.demo-checkout .dp-pay').click();
    await p.locator('.paid-done h2:text-is("Payment successful")').waitFor();
  },
);

await step(
  'paying for yourself: checkout asks how; a pick-up paid from a bank app goes straight to paying, at the total shown',
  async () => {
    await as('Customer');
    await patch((S) => {
      S.money_off = false;
    }, '/bimpes-beauty');
    await p.locator('.pcard:not(:has(.pname:text-is("Hair growth oil"))) button[data-inc]').first().click();
    await tab('Cart').click();
    await p.locator('button:has-text("Checkout")').click();
    await see('How will you pay?');
    await p.locator('button[role="radio"]:has-text("pick it up")').click();
    const num = async () => Number((await p.locator('.co-bar-total strong').innerText()).replace(/\D/g, ''));
    await p.locator('.choice:has-text("Direct to shop")').click();
    const toShop = await num();
    await p.locator('.choice:has-text("Bank transfer")').click();
    const online = await num();
    expect(online > toShop, 'the online total has nothing added');
    expect(!/service fee|card fee/i.test(await text()), 'a fee line shows at checkout');
    await p.locator('button:has-text("Place order")').click();
    await p.locator('.demo-checkout .dp-pay').waitFor();
    expect(
      (await p.locator('.demo-checkout .dp-ways').innerText()).trim() === 'Transfer',
      'the bank app does not open on transfer',
    );
    expect(
      Number((await p.locator('.demo-checkout .dp-amt').innerText()).replace(/\D/g, '')) === online,
      'the payment is not the total shown at checkout',
    );
    await p.locator('.demo-checkout .dp-pay').click();
    await p.locator('h2:has-text("Paid")').first().waitFor();
  },
);

await step('the shop sees how its codes did and makes a new one in the Shop tab', async () => {
  await as('Shop owner');
  await nav('Shop');
  await see('Sales and discount codes');
  await p.locator('.promo-codes li:has-text("BF15"):has-text("Used 1/100")').waitFor();
  await p.locator('.promos button:has-text("New code")').click();
  await p.locator('#cpCode').fill('xmas10');
  await p.locator('#cpValue').fill('10');
  await p.locator('.promos button:has-text("Save code")').click();
  await p.locator('.promo-codes li:has-text("XMAS10")').waitFor();
});

// ---------------- alerts that bring people back (update 035) ----------------
await step(
  'a slow week: the Sales tab offers a quick sale; one tap starts the code and banner and opens Announcements ready',
  async () => {
    const dow = new Date(Date.now() + 3600e3).getUTCDay();
    if (dow === 1 || dow === 2)
      return console.log('      (Monday or Tuesday: the slow-week card waits until Wednesday)');
    await as('Shop owner');
    // the earlier steps sold a lot this week: move those sales back a week, so this week is slow whatever the day
    await patch((S) =>
      S.orders.forEach((o) => {
        if (o.paid_at && Date.parse(o.paid_at) > Date.now() - 6 * 864e5)
          o.paid_at = new Date(Date.parse(o.paid_at) - 7 * 864e5).toISOString();
      }),
    );
    await nav('Sales');
    await p.locator('.slow-card:has-text("Sales are slower this week")').waitFor();
    await p.locator('.slow-card .filter:text-is("15%")').click();
    await p.locator('.slow-card button:has-text("Start 15% off")').click();
    await see('SAVE15 is on');
    await p.locator('.news-form').waitFor();
    expect(
      (await p.locator('.news-form .choice[aria-checked="true"]').innerText()).includes('Sale'),
      'Sale is not picked',
    );
    await p
      .waitForFunction(
        () => /^SAVE15/.test((document.querySelector('#newsCode').selectedOptions[0] || {}).text || ''),
        null,
        { timeout: 4000 },
      )
      .catch(() => expect(false, 'the code is not picked'));
    expect((await p.locator('.news-pick[aria-pressed="true"]').count()) > 0, 'no products picked');
    expect(await p.locator('.news-form button:has-text("Announce")').isEnabled(), 'Announce is not ready');
    await p.locator('.news-form button:has-text("Cancel")').click();
    await nav('Sales');
    await pause(400);
    expect((await p.locator('.slow-card').count()) === 0, 'the slow-week card is still there with a sale on');
  },
);

await step("a signed-in customer's cart is kept on the account: it comes back on another phone", async () => {
  await as('Customer');
  await patch((S) => (S.saved_carts = []), '/bimpes-beauty');
  const add = p.locator('.pcard:not(:has(.pname:text-is("Hair growth oil"))) button[data-inc]').first();
  await add.click();
  await add.click();
  await pause(1800);
  await patch((S) => {}, '/bimpes-beauty/cart');
  await p.evaluate(() =>
    Object.keys(localStorage)
      .filter((k) => k.startsWith('shopdesk-cart:'))
      .forEach((k) => localStorage.removeItem(k)),
  );
  await p.reload();
  await p.locator('.demo-bar').waitFor();
  await p.locator('.stepper .qty').first().waitFor();
  expect(
    (await p.locator('.stepper .qty').first().innerText()).trim() === '2',
    'the cart did not come back from the account',
  );
  await patch((S) => (S.saved_carts = []), '/');
  await p.evaluate(() =>
    Object.keys(localStorage)
      .filter((k) => k.startsWith('shopdesk-cart:'))
      .forEach((k) => localStorage.removeItem(k)),
  );
});

await step(
  'a shop announces Black Friday with a code: its past customer gets an alert, sees it in the Shops tab and on the shop page',
  async () => {
    await as('Shop owner');
    await nav('Shop');
    await p.locator('.news-card').waitFor();
    expect(
      /hears? your news/.test(await p.locator('.news-card .promo-head').innerText()),
      'the audience line is missing',
    );
    await p.locator('.news-card button:has-text("New")').click();
    await p.locator('.news-form .choice:has-text("Black Friday")').click();
    await p.locator('.news-pick').nth(0).click();
    await p.locator('.news-pick').nth(1).click();
    await p
      .locator('#newsCode')
      .selectOption({ label: /^BF15/ })
      .catch(async () => {
        const v = await p.locator('#newsCode option').filter({ hasText: 'BF15' }).getAttribute('value');
        await p.locator('#newsCode').selectOption(v);
      });
    await p.locator('#newsBody').fill('This weekend only.');
    await p.locator('.news-form button:has-text("Announce")').click();
    await p.locator('.news-poster img').waitFor();
    await p.locator('.news-poster button:has-text("Done")').click();
    await p.locator('.news-list li:has-text("Black Friday: 15% off with code BF15.")').waitFor();
    expect(
      (await p.locator('.news-card button:has-text("Next one tomorrow")').count()) === 1,
      'a second announcement today is allowed',
    );
    await as('Customer');
    await tab('Shops').click();
    await p.locator('.feed-card:has-text("Black Friday: 15% off with code BF15.")').waitFor();
    await p.locator('.feed-card').first().click();
    await p.locator('.news-strip:has-text("Black Friday")').waitFor();
    expect((await p.locator('.follow-btn').innerText()) === 'Following', 'a past customer is not following');
    await p.locator('.follow-btn').click();
    await p.locator('.follow-btn:text-is("Follow")').waitFor();
    await p.locator('.follow-btn').click();
    await p.locator('.follow-btn:text-is("Following")').waitFor();
  },
);

// ---------------- tablets and laptops ----------------
await step(
  'on a laptop the tabs sit in a side rail, shop owners see orders side by side, and customers see their cart beside the products',
  async () => {
    await p.setViewportSize({ width: 1440, height: 900 });
    try {
      await as('Shop owner');
      await nav('Orders');
      const rail = await p.locator('nav.tabs').boundingBox();
      expect(rail && rail.width < 300 && rail.height > 500, 'the tabs are not a side rail');
      await p.locator('.filter:has-text("Done")').click();
      const cards = p.locator('.orders-grid > article.card');
      await cards.nth(1).waitFor();
      const [a, b] = [await cards.nth(0).boundingBox(), await cards.nth(1).boundingBox()];
      expect(Math.abs(a.y - b.y) < 2 && b.x > a.x, 'orders are not side by side');
      await as('Customer');
      await patch((S) => (S.saved_carts = []), '/bimpes-beauty');
      await p.locator('.pcard button[data-inc]').first().click();
      await p.locator('.cart-aside .cart-line').first().waitFor();
      await p.locator('.cart-aside button:has-text("Checkout")').click();
      await see('Place order');
    } finally {
      await p.setViewportSize({ width: 390, height: 844 });
    }
    await patch((S) => (S.saved_carts = []), '/');
    await p.evaluate(() =>
      Object.keys(localStorage)
        .filter((k) => k.startsWith('shopdesk-cart:'))
        .forEach((k) => localStorage.removeItem(k)),
    );
  },
);

await step(
  'a shop gets verified: a photo of the ID, no selfie, sent; the tick shows on the Shop tab and the shop page',
  async () => {
    await as('Shop owner');
    await nav('Shop');
    const v = p.locator('section.card:has(h2:text-is("Get verified"))');
    await v.waitFor();
    expect((await v.innerText()).includes('BIMPE ADEYEMI'), 'the bank account name is not shown');
    expect(await v.locator('button:has-text("Send")').isDisabled(), 'Send works without photos');
    await v.locator('input[type=file]').setInputFiles(photo);
    await v.locator('.v-tile.set img').first().waitFor();
    expect(!(await v.locator('button.v-tile:has-text("Selfie")').count()), 'a selfie is still asked for');
    await v.locator('#vName').fill('Bimpe Adeyemi');
    await v.locator('button:has-text("Send")').click();
    await see('Checking your shop');
    await p
      .locator('.card.v-done')
      .waitFor({ timeout: 4000 })
      .catch(() => {});
    await pause(6500);
    await p.reload();
    await p.locator('.demo-bar').waitFor();
    await nav('Shop');
    await p.locator('.card.v-done').waitFor();
    await as('Customer');
    await patch(() => {}, '/bimpes-beauty');
    await p.locator('.shop-title h2 .v-tick').waitFor();
    await patch((S) => {
      const s = S.shops.find((x) => x.slug === 'bimpes-beauty');
      s.verify_status = 'none';
    }, '/bimpes-beauty');
    expect((await p.locator('.shop-title h2 .v-tick').count()) === 0, 'the tick still shows');
  },
);

await step('no errors in the page', async () => {
  expect(pageErrors.length === 0, 'page errors: ' + pageErrors.join(' | '));
});

await browser.close();
server.close();
console.log(failures ? `\n${failures} of ${n} steps failed.` : `\nAll ${n} steps passed.`);
process.exit(failures ? 1 : 0);
