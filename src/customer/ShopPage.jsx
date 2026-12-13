// /<shop-name>: a shop's order page. Customers pick products (and a size, when a product has them), sign in
// (if they aren't already) and place the order.
import React, { useCallback, useEffect, useRef, useState } from 'react';
import { supabase } from '../lib/database.js';
import { naira } from '../lib/money.js';
import { photoUrl } from '../lib/photos.js';
import { errText, navigate } from '../lib/helpers.js';
import { kick } from '../lib/alerts.js';
import { useInbox, InboxToast } from './inbox.jsx';
import { CustomerTabs } from './CustomerTabs.jsx';
import { noteShop, rememberShop } from './myShops.js';
import { Page } from '../shared/Page.jsx';
import { LoadError } from '../shared/LoadError.jsx';
import { SignIn } from '../shared/SignIn.jsx';
import { ReportShopForm } from '../shared/ReportShopForm.jsx';
import { rememberOrder } from './savedOrders.js';
import { useMedia, WIDE } from '../lib/media.js';
import { accountCart, loadCart, saveCart, clearCart, fitCart } from './cart.js';
import { onSale, optionWord, options, payPrice, priceFrom } from '../lib/products.js';
import { useBusy } from '../lib/busy.js';
import { Skeleton } from '../shared/Skeleton.jsx';
import { AreaPicker } from './AreaPicker.jsx';
import { areaIn } from './areas.js';
import { noteSource, sourceFor, visitorId } from './source.js';
import { PinIcon, Star } from './NearYou.jsx';
import { AddressSheet, loadAddresses } from './Addresses.jsx';
import { useMoneySwitches, money } from '../lib/moneyApi.js';
import { PayWith, howsFor, lastHow, keepHow, onlineTotal } from '../shared/PayWays.jsx';
import { VerifiedTick } from '../shared/VerifiedTick.jsx';

// "₦8,000 ₦9,500": the price to pay, with the old one crossed out during a sale
// an address that already says where it is near (saved with a landmark before)
const LANDMARK = /\b(near|opposite|beside|behind|after|before|close to|by)\b/i;
// A landmark that only repeats the street or area ("near Obawole" for an Obawole address) doesn't help the rider.
const words = (s) => String(s || '').toLowerCase().replace(/\b(near|opposite|beside|behind|after|before|close to|by|the|street|st|road|rd|avenue|ave|close|estate|area)\b/g, ' ').match(/[a-z0-9]+/g) || [];
function repeatsAddress(landmark, address) {
  const l = words(landmark);
  const a = new Set(words(address));
  return l.length > 0 && l.every((w) => a.has(w));
}

function Price({ x }) {
  return (
    <>
      {naira(payPrice(x))}
      {onSale(x) && (
        <>
          {' '}
          <s className="was">{naira(x.price)}</s>
        </>
      )}
    </>
  );
}

// A product's sheet: what the shop says about it (with a bigger photo), then choosing a size, or how many.
// Products without a description only open it to choose a size.
function ProductSheet({ p, cart, set, onClose }) {
  const done = useRef(null);
  // closing slides the sheet down first (a fifth of a second), then it goes
  const [closing, setClosing] = useState(false);
  const leaving = useRef(false);
  const close = useCallback(() => {
    if (leaving.current) return;
    leaving.current = true;
    setClosing(true);
    setTimeout(() => onClose(p.id), 200);
  }, [onClose, p.id]);
  useEffect(() => {
    const key = (e) => e.key === 'Escape' && close();
    window.addEventListener('keydown', key);
    if (done.current) done.current.focus({ preventScroll: true });
    return () => window.removeEventListener('keydown', key);
  }, [close]);
  const word = optionWord(p);
  const opts = options(p);
  const about = (p.description || '').trim();
  const pf = priceFrom(p);
  const q = cart[p.id] || 0;
  return (
    <div
      className={'overlay bottom' + (closing ? ' closing' : '')}
      onClick={(e) => e.target === e.currentTarget && close()}
    >
      <div className="modal sheet" role="dialog" aria-modal="true" aria-labelledby="sheetTitle">
        {about ? (
          <>
            <img className="sheet-photo" src={photoUrl(p.photo_path)} alt={p.name} />
            <div>
              <h2 id="sheetTitle" className="sheet-title">
                {p.name}
              </h2>
              <div className="pprice">
                {opts.length ? (
                  <>
                    {pf.from ? <span className="from">from </span> : null}
                    {naira(pf.price)}
                    {pf.was ? (
                      <>
                        {' '}
                        <s className="was">{naira(pf.was)}</s>
                      </>
                    ) : null}
                  </>
                ) : (
                  <Price x={p} />
                )}
              </div>
            </div>
            {p.make_days > 0 && <div className="sub made">Made to order · ready {p.make_days} days after you pay</div>}
            <p className="about">{about}</p>
            {opts.length > 0 && <div className="sub">Choose a {word}</div>}
          </>
        ) : (
          <div className="row" style={{ justifyContent: 'flex-start', gap: 12 }}>
            <img className="thumb" src={photoUrl(p.photo_path)} alt="" />
            <div>
              <h2 id="sheetTitle" className="sheet-title">
                {p.name}
              </h2>
              <div className="sub">
                Choose a {word}
                {p.make_days > 0 ? ` · made to order, ready ${p.make_days} days after you pay` : ''}
              </div>
            </div>
          </div>
        )}
        {!opts.length && (
          <ul className="optpick">
            <li
              className={p.stock > 0 ? (q > 0 ? 'on' : '') : 'out'}
              onClick={(e) => {
                if (p.stock > 0 && q < p.stock && !e.target.closest('button')) set(p.id, q + 1);
              }}
            >
              <div>
                <strong>{p.stock > 0 ? (q > 0 ? 'In your cart' : 'Add to cart') : 'Sold out'}</strong>
                <div className="sub num">
                  <Price x={p} />
                  {p.stock > 0 && p.stock <= 3 ? ` · ${p.stock} left` : ''}
                </div>
              </div>
              {p.stock > 0 && (
                <div className="stepper">
                  {q > 0 && (
                    <>
                      <button className="step" onClick={() => set(p.id, q - 1)} aria-label={'One less ' + p.name}>
                        −
                      </button>
                      <span className="qty">{q}</span>
                    </>
                  )}
                  <button
                    className="step"
                    data-inc="1"
                    onClick={() => set(p.id, Math.min(p.stock, q + 1))}
                    disabled={q >= p.stock}
                    aria-label={'Add ' + p.name}
                  >
                    +
                  </button>
                </div>
              )}
            </li>
          </ul>
        )}
        {opts.length > 0 && (
          <ul className="optpick">
            {opts.map((o) => {
              const k = p.id + ':' + o.id,
                q = cart[k] || 0;
              return (
                // the whole row is a big tap target: tapping it adds one of that size
                <li
                  key={o.id}
                  className={o.stock > 0 ? (q > 0 ? 'on' : '') : 'out'}
                  onClick={(e) => {
                    if (o.stock > 0 && q < o.stock && !e.target.closest('button')) set(k, q + 1);
                  }}
                >
                  <div>
                    <strong>{o.name}</strong>
                    <div className="sub num">
                      <Price x={o} />
                      {o.stock > 0 && o.stock <= 3 ? ` · ${o.stock} left` : ''}
                      {o.stock > 0 ? '' : ' · sold out'}
                    </div>
                  </div>
                  {o.stock > 0 && (
                    <div className="stepper">
                      {q > 0 && (
                        <>
                          <button
                            className="step"
                            onClick={() => set(k, q - 1)}
                            aria-label={`One less ${o.name}`}
                          >
                            −
                          </button>
                          <span className="qty">{q}</span>
                        </>
                      )}
                      <button
                        className="step"
                        data-inc="1"
                        onClick={() => set(k, Math.min(o.stock, q + 1))}
                        disabled={q >= o.stock}
                        aria-label={`Add ${p.name}, ${o.name}`}
                      >
                        +
                      </button>
                    </div>
                  )}
                </li>
              );
            })}
          </ul>
        )}
        <button className="btn" ref={done} onClick={close}>
          Done
        </button>
      </div>
    </div>
  );
}

// The search box's hint types out the shop's products one after another, like someone typing, until the customer
// taps the box. Phones set to reduce motion just see "Search <shop>".
function useTypingHint(names, plain, on) {
  const [hint, setHint] = useState(plain);
  const key = names.join('|');
  useEffect(() => {
    const calm = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    setHint(plain);
    if (!on || calm || names.length < 2) return undefined;
    let i = 0;
    let n = 0;
    let back = false;
    let t = setTimeout(function tick() {
      const word = names[i % names.length];
      n += back ? -1 : 1;
      setHint(n > 0 ? `Search “${word.slice(0, n)}${n < word.length || back ? '' : '”'}` : plain);
      let wait = back ? 28 : 70;
      if (!back && n >= word.length) {
        back = true;
        wait = 1600;
      } else if (back && n <= 0) {
        back = false;
        i++;
        wait = 900;
      }
      t = setTimeout(tick, wait);
    }, 1400);
    return () => clearTimeout(t);
    // names are compared by their text (key), so a fresh list of the same products doesn't restart it
  }, [key, plain, on]);
  return hint;
}

// The shop's latest news ("New: Coconut oil, 500ml"), above its products.
function NewsStrip({ news }) {
  const p = (news.products || []).find((x) => x.photo_path);
  return (
    <div className="news-strip" role="note">
      {p && <img src={photoUrl(p.photo_path)} alt="" />}
      <div>
        <strong>{news.line}</strong>
        {news.body && <span>{news.body}</span>}
      </div>
    </div>
  );
}

// /<shop>: the products; /<shop>/cart: the cart; /<shop>/checkout: who it's for, delivery, and placing the order.
export function ShopPage({ slug, step = 'shop' }) {
  const checkout = step === 'checkout';
  const cartPage = step === 'cart';
  const sw = useMoneySwitches(slug); // ShopDesk Delivery on: deliveries go with a courier and are paid online
  const [state, setState] = useState({ loading: true, shop: null, products: [], error: null });
  const [cart, setCart] = useState({}); // product id, or "product id:size id", -> how many (see cart.js)
  const [cartNote, setCartNote] = useState(''); // what changed in a saved cart since last time
  const [fol, setFol] = useState(null); // shop_follow: following, followers, this shop's latest news
  const [askFollow, setAskFollow] = useState(false); // signed out and tapped Follow: sign in first
  const [folErr, setFolErr] = useState('');
  const restored = useRef(false); // the saved cart is read once, when the shop's products first arrive
  const reading = useRef(false);
  const [ready, setReady] = useState(false); // the saved cart has been read (so an empty cart really is empty)
  const [saved, setSaved] = useState(null); // the customer's saved details, from their last order
  const [editDetails, setEditDetails] = useState(false);
  const [editAddr, setEditAddr] = useState(false);
  const [addrs, setAddrs] = useState([]); // their saved delivery addresses, used last first
  const [addrSheet, setAddrSheet] = useState(false);
  const [picking, setPicking] = useState(null); // the product whose sheet is open (its details, or its sizes)
  const [find, setFind] = useState(''); // search this shop's products
  const [inSearch, setInSearch] = useState(false); // the search box is being used
  const [form, setForm] = useState({ name: '', phone: '', mode: 'delivery', address: '', area: '', landmark: '', note: '', payer: 'me' });
  const [how, setHow] = useState(''); // how the customer pays: bank app, card, or straight to the shop
  const [cp, setCp] = useState(null); // checkout_pay: can this shop be paid online, and ShopDesk's fee
  useEffect(() => {
    if (!checkout) return;
    supabase.rpc('checkout_pay', { p_slug: slug }).then(({ data, error }) => setCp(error ? null : data));
  }, [checkout, slug]);
  const [codeOpen, setCodeOpen] = useState(false); // the discount code box
  const [codeIn, setCodeIn] = useState('');
  const [coupon, setCoupon] = useState(null); // the code that worked: { code, kind, value, min_total }
  const [codeMsg, setCodeMsg] = useState('');
  const [codeBusy, setCodeBusy] = useState(false);
  const [areaOpen, setAreaOpen] = useState(false);
  const [areaPicked, setAreaPicked] = useState(false); // they chose the area themselves: typing doesn't change it
  // where this customer came from (Instagram, TikTok, a WhatsApp link...), for the shop's report
  useEffect(() => noteSource(slug), [slug]);
  // the shop hears that someone is looking (the database decides how often)
  useEffect(() => {
    supabase.rpc('note_visit', { p_slug: slug, p_visitor: visitorId() }).then(({ data }) => data === true && kick());
  }, [slug]);
  const [msg, setMsg] = useState('');
  const [busy, setBusy] = useState(false);
  const [reporting, setReporting] = useState(false);
  const [me, setMe] = useState(null);
  const [isShop, setIsShop] = useState(null); // signed in as this shop's own owner: they can look, not order
  const wide = useMedia(WIDE); // a laptop: the cart sits beside the products
  const [mine, setMine] = useState([]); // this customer's orders with this shop, for Report this shop
  const [uid, setUid] = useState(null);
  // Customers order from their account. Sign-in happens at checkout, so the cart is kept; then their saved details fill in.
  // Shop owners can buy from other shops like anyone else; on their own shop's page they're told they can't order from it.
  useEffect(() => {
    const use = async (session) => {
      if (!session) {
        setIsShop(false);
        setMe('');
        setUid(null);
        return;
      }
      // Ask both questions at once (is this a shop's account? any saved details?), then show the form already filled in.
      const [{ data: a }, { data: c }, list] = await Promise.all([
        supabase.rpc('my_account'),
        supabase.from('customers').select('name, phone, address, area').maybeSingle(),
        loadAddresses(),
      ]);
      const shopAccount = !!(a && a.shop_slug === slug);
      if (c && !shopAccount) setSaved(c);
      if (!shopAccount) setAddrs(list);
      // the address used last comes first; before addresses were a list, it was the one saved with their details
      const home = list[0] || (c && c.address ? { address: c.address, area: c.area } : null);
      if ((c || home) && !shopAccount)
        setForm((f) => ({
          ...f,
          name: f.name || (c && c.name) || '',
          phone: f.phone || (c && c.phone) || '',
          address: f.address || (home ? home.address : ''),
          area: f.area || (home ? home.area || areaIn(home.address) : ''),
        }));
      setIsShop(shopAccount);
      setMe(session.user.email);
      if (!shopAccount) setUid(session.user.id);
      if (!shopAccount)
        supabase.rpc('my_orders').then(({ data }) => setMine((data || []).filter((o) => o.slug === slug)));
    };
    supabase.auth.getSession().then(({ data }) => use(data.session));
    // Supabase calls must not run inside this callback (they can lock up), so run them just after it.
    const { data } = supabase.auth.onAuthStateChange((_e, session) => {
      setTimeout(() => use(session), 0);
    });
    return () => data.subscription.unsubscribe();
  }, [slug]);
  const loadShop = useCallback(
    () =>
      supabase.rpc('get_storefront', { p_slug: slug }).then(({ data, error }) => {
        // a connection problem keeps the page's products if it had them, and says so; it never says the shop is closed
        if (error) setState((s) => ({ ...s, loading: false, error }));
        else
          setState({
            loading: false,
            shop: data && data.shop,
            products: (data && data.products) || [],
            error: null,
          });
      }),
    [slug],
  );
  useEffect(() => {
    loadShop();
  }, [loadShop]);
  // the cart from last time (this browser's, or the account's from another phone), fitted to what's in stock now;
  // from then on every change is kept
  useEffect(() => {
    if (reading.current || state.loading || !state.shop) return;
    reading.current = true;
    const products = state.products;
    const use = (items) => {
      const fit = fitCart(items, products);
      restored.current = true;
      setCart(fit.items);
      setCartNote(fit.note);
      setReady(true);
    };
    const here = loadCart(slug);
    if (Object.keys(here).length) use(here);
    else accountCart(slug).then(use);
  }, [state.loading, state.shop, state.products, slug]);
  useEffect(() => {
    if (restored.current) saveCart(slug, cart);
  }, [cart, slug]);
  useBusy(state.loading || busy);
  // the Shops tab keeps this shop, with three of its product photos and a short line on what it sells
  useEffect(() => {
    if (!state.shop) return;
    const ps = state.products;
    const pics = [...ps.filter((p) => p.stock > 0), ...ps.filter((p) => !(p.stock > 0))]
      .map((p) => p.photo_path)
      .filter(Boolean);
    rememberShop(slug, state.shop.name, {
      photos: [...new Set(pics)].slice(0, 3),
      blurb: ps.length ? (ps.length > 1 ? `${ps[0].name} and ${ps.length - 1} more` : ps[0].name) : '',
    });
  }, [state.shop, state.products, slug]);
  // and what's in its cart comes to (shown on the Shops tab)
  const subNow = useRef(0);
  useEffect(() => {
    if (ready) noteShop(slug, { cartTotal: subNow.current });
  }, [cart, ready, slug]);
  const hint = useTypingHint(
    state.products.slice(0, 6).map((p) => p.name),
    'Search ' + (state.shop ? state.shop.name : 'this shop'),
    step === 'shop' && !find && !inSearch,
  );
  // a shop writes about another order while they browse: a pop-up, and the count on My orders
  const inbox = useInbox(uid, { title: state.shop ? state.shop.name : 'ShopDesk' });
  const cartAlerts = inbox.cartCount;
  useEffect(() => {
    if (cartAlerts && (cartPage || checkout)) inbox.unread.markRead(null, 'cart_reminder');
  }, [cartAlerts, cartPage, checkout]); // eslint-disable-line react-hooks/exhaustive-deps
  // following this shop, and its latest news
  const shopSlug = state.shop && state.shop.slug;
  useEffect(() => {
    if (!shopSlug) return;
    supabase.rpc('shop_follow', { p_slug: shopSlug }).then(({ data, error }) => !error && setFol(data));
  }, [shopSlug, me]);
  async function toggleFollow() {
    setFolErr('');
    if (!me) {
      setAskFollow(true);
      return;
    }
    const { data, error } = await supabase.rpc('follow_shop', { p_slug: shopSlug, p_on: !fol.following });
    if (error) setFolErr(errText(error));
    else setFol(data);
  }
  // a sheet that finishes closing after another one opened leaves the new one open
  const closeSheet = useCallback((id) => setPicking((x) => (x === id ? null : x)), []);
  // the bar at the bottom on the shop and the cart (not on checkout)
  const tabs = checkout ? null : (
    <CustomerTabs
      active={step === 'cart' ? 'cart' : 'shops'}
      unread={inbox.count}
      shopNews={inbox.shopCount}
    />
  );

  if (state.loading)
    return (
      <Page tabs={tabs}>
        <Skeleton kind={step === 'shop' ? 'shop' : 'list'} />
      </Page>
    );
  if (!state.shop && state.error)
    return (
      <Page>
        <LoadError error={state.error} onRetry={loadShop} what="this shop" />
      </Page>
    );
  if (!state.shop)
    return (
      <Page>
        <div className="center">
          <h2>This shop isn't taking orders</h2>
          <p className="note">Check the link with the shop.</p>
          <a className="btn ghost" href="/shops">
            See shops near you
          </a>
        </div>
      </Page>
    );
  const { shop, products } = state;
  // the cart, line by line: a product, or a product in one size
  const lines = [];
  products.forEach((p) => {
    if (options(p).length)
      options(p).forEach((o) => {
        const q = cart[p.id + ':' + o.id] || 0;
        if (q > 0)
          lines.push({ key: p.id + ':' + o.id, p, o, q, price: payPrice(o), name: `${p.name} · ${o.name}` });
      });
    else if (cart[p.id] > 0) lines.push({ key: p.id, p, q: cart[p.id], price: payPrice(p), name: p.name });
  });
  const sub = lines.reduce((a, l) => a + l.q * l.price, 0);
  // what the code takes off, worked out the same way as the database (which checks it again when the order is placed)
  const off = !coupon || sub < coupon.min_total ? 0
    : Math.max(0, Math.min(coupon.kind === 'percent' ? Math.floor((sub * coupon.value) / 100) : coupon.value, sub - 100));
  const due = sub - off;
  subNow.current = sub;
  const sheet = picking && products.find((p) => p.id === picking);
  const words = find.trim().toLowerCase();
  const shown = words
    ? products.filter((p) => (p.name + ' ' + (p.description || '')).toLowerCase().includes(words))
    : products;
  const custPays = shop.delivery_paid_by === 'customer';
  // Paying for yourself: by bank app or card when this shop can be paid online (a ShopDesk Delivery order is paid online
  // only), or straight to the shop. It's paid right after it's placed when the total is already known: a pick-up, or a
  // delivery the shop doesn't charge for.
  const hows = cp && cp.online ? howsFor((sw.delivery && form.mode === 'delivery') || !!sw.owes) : [];
  const chosen = hows.length ? (hows.includes(how) ? how : lastHow(hows)) : 'shop';
  const payNow = form.payer !== 'other' && chosen !== 'shop' && (form.mode === 'pickup' || (!sw.delivery && !custPays));
  const total = payNow ? onlineTotal(due, cp) : due;
  const set = (id, q) => {
    setCart((c) => ({ ...c, [id]: Math.max(0, q) }));
    setCartNote('');
  };
  const count = lines.reduce((a, l) => a + l.q, 0);
  const toShop = () => navigate('/' + slug);
  const toCart = () => navigate('/' + slug + '/cart');
  const toCheckout = () => navigate('/' + slug + '/checkout');
  // the top bar on every page of the shop: the shop's name (back to the shop) and My orders
  const top = { title: shop.name, titleHref: '/' + slug, tabs };
  const foot = (
    <footer className="page-foot">
      <button className="linkbtn" onClick={() => setReporting(!reporting)} aria-expanded={reporting}>
        Report this shop
      </button>
      <span aria-hidden="true">·</span>
      <a href="/privacy">Privacy</a>
      <span aria-hidden="true">·</span>
      <a href="/terms">Terms</a>
    </footer>
  );
  // returning customers see their saved details in one line, with Change; first-timers fill them in
  const detailsForm = editDetails || !(saved && saved.name && saved.phone);
  const addrForm = editAddr || !(form.address && (addrs.length || (saved && saved.address))) || (form.mode === 'delivery' && !LANDMARK.test(form.address));

  async function applyCode() {
    const c = codeIn.replace(/\s/g, '').toUpperCase();
    if (c.length < 3) {
      setCodeMsg('Type the code.');
      return;
    }
    setCodeBusy(true);
    setCodeMsg('');
    const { data, error } = await supabase.rpc('check_coupon', { p_slug: slug, p_code: c, p_total: sub });
    setCodeBusy(false);
    if (error) {
      setCodeMsg(errText(error));
      return;
    }
    setCoupon(data);
    setCodeOpen(false);
    setCodeIn('');
  }

  async function place() {
    const items = lines.map((l) => ({ product_id: l.p.id, ...(l.o ? { option_id: l.o.id } : {}), qty: l.q }));
    if (!items.length) {
      setMsg('Pick at least one item.');
      return;
    }
    if (!form.name.trim()) {
      setEditDetails(true);
      setMsg('Add your name.');
      return;
    }
    if (!/\d{7,}/.test(form.phone.replace(/\D/g, ''))) {
      setEditDetails(true);
      setMsg('Add your phone number.');
      return;
    }
    // a rider has to find them: a full address, the area, and a landmark (a saved address may already have one)
    const street = form.address.trim();
    const marked = LANDMARK.test(street);
    if (form.mode === 'delivery') {
      const why =
        street.length < 8 || street.split(/\s+/).length < 2
          ? 'Add your full address: house number, street and area.'
          : !form.area
            ? 'Pick your area.'
            : !marked && form.landmark.trim().length < 3
              ? 'Add a landmark near you so the rider can find you.'
              : !marked && repeatsAddress(form.landmark, street + ' ' + form.area)
                ? 'Name a place near you, like a church, school, filling station or bus stop. Not the street or area again.'
                : '';
      if (why) {
        setEditAddr(true);
        setMsg(why);
        return;
      }
    }
    const address = form.mode !== 'delivery' || marked ? street : (street + (LANDMARK.test(form.landmark) ? ', ' : ', near ') + form.landmark.trim()).slice(0, 160);
    setBusy(true);
    setMsg('');
    const { data, error } = await supabase.rpc('place_order', {
      p_slug: slug,
      p_customer: { ...form, address, source: sourceFor(slug), ...(coupon && off > 0 ? { coupon: coupon.code } : {}) },
      p_items: items,
    });
    setBusy(false);
    if (error) {
      setMsg(errText(error));
      // something sold out or changed meanwhile: show today's stock and fit the cart to it
      if (error.code === 'P0001') {
        const fresh = await supabase.rpc('get_storefront', { p_slug: slug });
        if (!fresh.error && fresh.data) {
          setState((st) => ({ ...st, shop: fresh.data.shop, products: fresh.data.products || [] }));
          const fit = fitCart(cart, fresh.data.products || []);
          setCart(fit.items);
          setCartNote(fit.note);
        }
      }
      return;
    }
    rememberOrder(data.token);
    clearCart(slug);
    kick();
    // someone else paying: the order page opens on the pay link to send them; paying yourself: the order page remembers how
    try {
      if (form.payer === 'other') sessionStorage.setItem('sd-ask-' + data.token, '1');
      else if (hows.length) sessionStorage.setItem('sd-how-' + data.token, chosen);
    } catch {
      /* without storage the order page still has both */
    }
    if (form.payer !== 'other' && hows.length) keepHow(chosen);
    if (payNow) {
      setBusy(true);
      try {
        const r = await money('pay', { token: data.token, how: chosen });
        window.location.assign(r.url);
        return;
      } catch {
        setBusy(false); // the order page offers the same choice again
      }
    }
    navigate('/o/' + data.token);
  }

  // one line of the cart: photo, name, price, and − / + (the cart page, and beside the products on a laptop)
  const cartLine = (l) => {
    const left = l.o ? l.o.stock : l.p.stock;
    return (
      <li key={l.key} className="oitem cart-line">
        <img className="oitem-img" src={photoUrl(l.p.photo_path)} alt="" />
        <span className="oitem-name">
          {l.name}
          <span className="sub num">
            {' '}
            {l.q > 1 ? `${naira(l.price)} each · ` : ''}
            {naira(l.price * l.q)}
          </span>
        </span>
        <span className="stepper">
          <button
            className="step"
            onClick={() => set(l.key, l.q - 1)}
            aria-label={l.q === 1 ? `Remove ${l.name}` : `One less ${l.name}`}
          >
            {l.q === 1 ? '×' : '−'}
          </button>
          <span className="qty">{l.q}</span>
          <button
            className="step"
            onClick={() => set(l.key, Math.min(left, 99, l.q + 1))}
            disabled={l.q >= Math.min(left, 99)}
            aria-label={`One more ${l.name}`}
          >
            +
          </button>
        </span>
      </li>
    );
  };
  const cartAside = wide && !isShop && (
    <aside className="cart-aside" aria-label="Your cart">
      <div className="page-head">
        <h2>Your cart</h2>
        {count > 0 && (
          <span className="sub">
            {count} item{count === 1 ? '' : 's'}
          </span>
        )}
      </div>
      {lines.length ? (
        <>
          <ul className="oitems">{lines.map(cartLine)}</ul>
          <button className="btn" onClick={toCheckout}>
            Checkout · {naira(sub)}
          </button>
        </>
      ) : (
        <p className="note">Nothing yet</p>
      )}
    </aside>
  );

  if (step === 'shop')
    return (
      <Page
        {...top}
        right={
          <a className="near-pill" href="/shops">
            <PinIcon />
            Near you
          </a>
        }
      >
        <div className="shop-split">
          <div className="shop-main">
            {shop.banner && (
              <div className="sale-banner" role="note">
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="M3 12l9-9h8v8l-9 9zM15.5 8.5h.01" />
                </svg>
                <span>{shop.banner}</span>
              </div>
            )}
            <div className="shop-intro">
              <div className="shop-title">
                <h2>
                  {shop.name}
                  {shop.verified && <VerifiedTick />}
                </h2>
                {fol && !fol.mine && (
                  <button className={'follow-btn' + (fol.following ? ' on' : '')} aria-pressed={fol.following} onClick={toggleFollow}>
                    {fol.following ? 'Following' : 'Follow'}
                  </button>
                )}
              </div>
              {shop.ratings > 0 && (
                <a className="rating-chip" href={'/' + slug + '/ratings'}>
                  <Star />
                  <b>{Number(shop.rating).toFixed(1)}</b>
                  <span>
                    · {shop.ratings} rating{shop.ratings === 1 ? '' : 's'}
                  </span>
                  <svg className="chev" viewBox="0 0 24 24" aria-hidden="true">
                    <path d="M9 5l7 7-7 7" />
                  </svg>
                </a>
              )}
              {fol && fol.followers > 0 && (
                <span className="sub follow-count">
                  {fol.followers} follower{fol.followers === 1 ? '' : 's'}
                </span>
              )}
            </div>
            {folErr && <p className="err">{folErr}</p>}
            {askFollow && !me && (
              <section className="card boxed">
                <SignIn compact title={`Sign in to follow ${shop.name}`} path={'/' + slug} />
              </section>
            )}
            {fol && fol.news && <NewsStrip news={fol.news} />}
            {cartNote && <p className="note cart-note">{cartNote}</p>}
            {products.length > 4 && (
              <div className="search">
                <label htmlFor="shopSearch" className="visually-hidden">
                  Search {shop.name}
                </label>
                <input
                  id="shopSearch"
                  type="search"
                  value={find}
                  onChange={(e) => setFind(e.target.value)}
                  onFocus={() => setInSearch(true)}
                  onBlur={() => setInSearch(false)}
                  placeholder={hint}
                  autoComplete="off"
                />
              </div>
            )}
            {words && !shown.length && (
              <p className="note">
                Nothing here matches “{find.trim()}”.{' '}
                <button className="linkbtn" onClick={() => setFind('')}>
                  Show everything
                </button>
              </p>
            )}
            {products.length ? (
              <div className="grid">
                {shown.map((p) => {
                  const opts = options(p);
                  const q = opts.length
                    ? opts.reduce((a, o) => a + (cart[p.id + ':' + o.id] || 0), 0)
                    : cart[p.id] || 0;
                  const pf = priceFrom(p);
                  const sale = opts.length ? pf.sale : onSale(p);
                  const about = !!(p.description || '').trim(); // the photo and name open its details
                  const details = about ? () => setPicking(p.id) : undefined;
                  return (
                    <div className="pcard" key={p.id}>
                      <div className={'pimg' + (p.stock ? '' : ' out')}>
                        <img
                          src={photoUrl(p.photo_path)}
                          alt={p.name}
                          loading="lazy"
                          onClick={details}
                          className={about ? 'tap' : undefined}
                        />
                        {sale && p.stock > 0 && <span className="saletag">Sale</span>}
                        {p.stock > 0 && opts.length > 0 && (
                          <div className="pill">
                            {q > 0 && <span className="qty">{q}</span>}
                            <button
                              className="step"
                              data-inc="1"
                              onClick={() => setPicking(p.id)}
                              aria-label={`Choose a ${optionWord(p)} of ${p.name}`}
                            >
                              +
                            </button>
                          </div>
                        )}
                        {p.stock > 0 && !opts.length && (
                          <div className="pill">
                            {q > 0 && (
                              <>
                                <button
                                  className="step"
                                  onClick={() => set(p.id, q - 1)}
                                  aria-label={'One less ' + p.name}
                                >
                                  −
                                </button>
                                <span className="qty">{q}</span>
                              </>
                            )}
                            <button
                              className="step"
                              data-inc="1"
                              onClick={() => set(p.id, Math.min(p.stock, q + 1))}
                              disabled={q >= p.stock}
                              aria-label={'Add ' + p.name}
                            >
                              +
                            </button>
                          </div>
                        )}
                      </div>
                      <div className={'pname' + (about ? ' tap' : '')} onClick={details}>
                        {p.name}
                      </div>
                      <div className="row">
                        <span className="pprice">
                          {opts.length ? (
                            <>
                              {pf.from ? <span className="from">from </span> : null}
                              {naira(pf.price)}
                              {pf.was ? (
                                <>
                                  {' '}
                                  <s className="was">{naira(pf.was)}</s>
                                </>
                              ) : null}
                            </>
                          ) : (
                            <Price x={p} />
                          )}
                        </span>
                        {!opts.length && p.stock > 0 && p.stock <= 3 && (
                          <span className="sub">{p.stock} left</span>
                        )}
                      </div>
                      {p.make_days > 0 && <div className="sub made">Made to order · {p.make_days} days</div>}
                      {opts.length > 0 && p.stock > 0 ? (
                        <button className="linkbtn optnames" onClick={() => setPicking(p.id)}>
                          {opts.map((o) => o.name).join(' · ')}
                        </button>
                      ) : (
                        about && (
                          <button className="linkbtn optnames" onClick={details}>
                            Details
                          </button>
                        )
                      )}
                    </div>
                  );
                })}
              </div>
            ) : (
              <p className="note">This shop hasn't added products yet.</p>
            )}
            {foot}
          </div>
          {cartAside}
        </div>
        {reporting && (
          <ReportShopForm slug={slug} orders={mine} signedIn={me !== ''} done={() => setReporting(false)} />
        )}
        {sheet && <ProductSheet key={sheet.id} p={sheet} cart={cart} set={set} onClose={closeSheet} />}
        <InboxToast inbox={inbox} />
      </Page>
    );

  if (!ready)
    return (
      <Page {...top}>
        <Skeleton kind="list" />
      </Page>
    );
  if (!lines.length)
    return (
      <Page {...top}>
        <div className="center empty">
          <span className="empty-icon" aria-hidden="true">
            <svg viewBox="0 0 24 24">
              <path d="M3 4h2.2l2.3 10.6a1.6 1.6 0 0 0 1.6 1.3h8.1a1.6 1.6 0 0 0 1.6-1.2L20.6 8H6" />
              <circle cx="9.5" cy="19.6" r="1.3" />
              <circle cx="17" cy="19.6" r="1.3" />
            </svg>
          </span>
          <h2>Your cart is empty</h2>
          {cartNote ? (
            <p className="note cart-note">{cartNote}</p>
          ) : null}
          <button className="btn" onClick={toShop}>
            Start shopping
          </button>
        </div>
        <InboxToast inbox={inbox} />
      </Page>
    );

  // ---------- the cart: what's in it, how many of each, and on to checkout ----------
  if (cartPage)
    return (
      <Page {...top}>
        <div className="page-head">
          <h2>Your cart</h2>
          <span className="sub">
            {count} item{count === 1 ? '' : 's'}
          </span>
        </div>
        {isShop && (
          <p className="note">
            <strong>This is your shop.</strong> You can't order from it.{' '}
            <a className="linkbtn" href="/">
              Go to my shop
            </a>
          </p>
        )}
        {cartNote && <p className="note cart-note">{cartNote}</p>}
        <section className="card boxed cart" aria-label="Your cart">
          <ul className="oitems">
            {lines.map(cartLine)}
          </ul>
          <div className="row">
            <span className="sub">Items</span>
            <span className="num">{naira(sub)}</span>
          </div>
          <div className="row">
            <span className="sub">Delivery</span>
            <span className="sub">{custPays ? 'The shop adds it' : 'Free'}</span>
          </div>
        </section>
        <div className="stack-sm">
          <button className="btn" onClick={toCheckout}>
            Checkout · {naira(sub)}
          </button>
          <button className="btn ghost" onClick={toShop}>
            Continue shopping
          </button>
        </div>
        <InboxToast inbox={inbox} />
      </Page>
    );

  // ---------- checkout: three cards (you, delivery, your order), with the total and Place order fixed at the bottom ----------
  const feeText =
    form.mode === 'pickup' ? 'None (pick-up)' : custPays ? (sw.delivery ? 'Courier price, added next' : 'The shop adds it') : 'Free';
  const plusDelivery = form.mode === 'delivery' && custPays;
  const canOrder = !!me && !isShop;
  return (
    <Page {...top} back={'/' + slug + '/cart'} kind={canOrder ? 'co-page' : undefined}>
      <div className="page-title">
        <h1>Checkout</h1>
      </div>
      {me === null ? (
        <Skeleton kind="list" />
      ) : me === '' ? (
        <section className="card boxed">
          <SignIn compact title="Sign in to order" path={'/' + slug + '/checkout'} note="Your cart stays." />
          <p className="note" style={{ fontSize: 12 }}>
            <a href="/privacy">Privacy</a> · <a href="/terms">Terms</a>
          </p>
        </section>
      ) : isShop ? (
        <section className="card boxed">
          <h2 style={{ fontSize: 16, margin: 0 }}>This is your shop</h2>
          <p className="note">You can't order from your own shop.</p>
          <div className="btns">
            <a className="btn small" href="/">
              Go to my shop
            </a>
          </div>
        </section>
      ) : (
        <>
          <section className="card boxed co-card" aria-label="Your details">
            <div className="row">
              <h2 className="co-title">You</h2>
              {!detailsForm && (
                <button className="linkbtn" onClick={() => setEditDetails(true)}>
                  Change
                </button>
              )}
            </div>
            {detailsForm ? (
              <>
                <div className="field">
                  <label htmlFor="cName">Your name</label>
                  <input
                    id="cName"
                    autoComplete="name"
                    value={form.name}
                    onChange={(e) => setForm({ ...form, name: e.target.value })}
                    placeholder="e.g. Funmi"
                  />
                </div>
                <div className="field">
                  <label htmlFor="cPhone">Phone number</label>
                  <input
                    id="cPhone"
                    inputMode="tel"
                    autoComplete="tel"
                    value={form.phone}
                    onChange={(e) => setForm({ ...form, phone: e.target.value })}
                    placeholder="e.g. 0809 123 4567"
                  />
                </div>
              </>
            ) : (
              <div className="co-me">
                <span className="co-av" aria-hidden="true">
                  {(form.name.trim()[0] || '?').toUpperCase()}
                </span>
                <div>
                  <strong>{form.name}</strong>
                  <span className="num">{form.phone}</span>
                </div>
              </div>
            )}
          </section>
          <section className="card boxed co-card" aria-label="Delivery">
            <h2 className="co-title">Delivery</h2>
            <div className="choices tiles" role="radiogroup" aria-label="Delivery or pick-up">
              <button
                className="choice"
                role="radio"
                aria-checked={form.mode === 'delivery'}
                onClick={() => setForm({ ...form, mode: 'delivery' })}
              >
                <strong>Deliver to me</strong>
                <span>{custPays ? 'The shop adds the delivery fee' : 'Free delivery'}</span>
                <i aria-hidden="true" />
              </button>
              <button
                className="choice"
                role="radio"
                aria-checked={form.mode === 'pickup'}
                onClick={() => setForm({ ...form, mode: 'pickup' })}
              >
                <strong>I'll pick it up</strong>
                <span>The shop tells you when it's ready</span>
                <i aria-hidden="true" />
              </button>
            </div>
            {form.mode === 'delivery' &&
              (addrForm ? (
                <div className="field">
                  <label htmlFor="cAddr">Delivery address</label>
                  <input
                    id="cAddr"
                    autoComplete="street-address"
                    value={form.address}
                    onChange={(e) => {
                      const address = e.target.value;
                      // the area comes from what they type ("…, Lekki Phase 1"), unless they picked one themselves
                      setForm((f) => ({ ...f, address, area: areaPicked ? f.area : areaIn(address) }));
                    }}
                    placeholder="House number, street and area"
                  />
                  {!LANDMARK.test(form.address) && (
                    <>
                      <label htmlFor="cMark">Landmark near you</label>
                      <input
                        id="cMark"
                        value={form.landmark}
                        maxLength={60}
                        onChange={(e) => setForm((f) => ({ ...f, landmark: e.target.value }))}
                        placeholder="e.g. opposite GTBank, beside the mosque"
                      />
                    </>
                  )}
                  <span className="area-line">
                    {form.area ? (
                      <>
                        Area: <strong>{form.area}</strong>
                      </>
                    ) : (
                      'Add your area so the shop knows where you are.'
                    )}{' '}
                    <button className="linkbtn" onClick={() => setAreaOpen(true)}>
                      {form.area ? 'Change' : 'Pick area'}
                    </button>
                  </span>
                  {addrs.length > 0 && (
                    <button className="linkbtn saved-addr" onClick={() => setAddrSheet(true)}>
                      Use a saved address
                    </button>
                  )}
                </div>
              ) : (
                <div className="co-addr">
                  <span className="co-pin" aria-hidden="true">
                    <PinIcon />
                  </span>
                  <div>
                    <strong>{form.address}</strong>
                    {form.area && <span className="sub">{form.area}</span>}
                  </div>
                  <button className="linkbtn" onClick={() => (addrs.length ? setAddrSheet(true) : setEditAddr(true))}>
                    Change
                  </button>
                </div>
              ))}
            {addrSheet && (
              <AddressSheet
                list={addrs}
                current={form.address}
                onPick={(a) => {
                  setEditAddr(false);
                  setAreaPicked(true);
                  setForm((f) => ({ ...f, address: a.address, area: a.area || areaIn(a.address) }));
                }}
                onNew={() => {
                  setAreaPicked(false);
                  setForm((f) => ({ ...f, address: '', area: '' }));
                  setEditAddr(true);
                }}
                onClose={() => setAddrSheet(false)}
              />
            )}
            {areaOpen && (
              <AreaPicker
                value={form.area}
                onPick={(a) => {
                  setAreaPicked(true);
                  setForm((f) => ({ ...f, area: a }));
                }}
                onClose={() => setAreaOpen(false)}
              />
            )}
          </section>
          <section className="card boxed co-card" aria-label="Who's paying">
            <h2 className="co-title">Who’s paying?</h2>
            <div className="choices tiles" role="radiogroup" aria-label="Who's paying">
              <button className="choice" role="radio" aria-checked={form.payer !== 'other'} onClick={() => setForm({ ...form, payer: 'me' })}>
                <strong>Myself</strong>
                <span>Pay on the next page</span>
                <i aria-hidden="true" />
              </button>
              <button className="choice" role="radio" aria-checked={form.payer === 'other'} onClick={() => setForm({ ...form, payer: 'other' })}>
                <strong>Someone else</strong>
                <span>Get a link to send them</span>
                <i aria-hidden="true" />
              </button>
            </div>
          </section>
          {form.payer !== 'other' && hows.length > 0 && (
            <section className="card boxed co-card" aria-label="How will you pay?">
              <PayWith big list={hows} value={chosen} onChange={setHow} disabled={busy} />
            </section>
          )}
          <section className="card boxed co-card" aria-label="Your order">
            <div className="row">
              <h2 className="co-title">
                Your order · {count} item{count === 1 ? '' : 's'}
              </h2>
              <button className="linkbtn" onClick={toCart}>
                Edit
              </button>
            </div>
            {cartNote && <p className="note cart-note">{cartNote}</p>}
            <ul className="co-items">
              {lines.map((l) => (
                <li key={l.key}>
                  {l.p.photo_path ? <img src={photoUrl(l.p.photo_path)} alt="" /> : <span className="co-noimg" />}
                  <div>
                    <strong>{l.name}</strong>
                    <span className="sub num">
                      {l.q} × {naira(l.price)}
                      {l.p.make_days > 0 ? ` · ready in ${l.p.make_days} days` : ''}
                    </span>
                  </div>
                  <span className="num">{naira(l.price * l.q)}</span>
                </li>
              ))}
            </ul>
            <div className="co-sums">
              <div className="row">
                <span className="sub">Items</span>
                <span className="num">{naira(sub)}</span>
              </div>
              {off > 0 && (
                <div className="row co-off">
                  <span>
                    Discount · {coupon.code}{' '}
                    <button className="linkbtn" onClick={() => setCoupon(null)}>
                      Remove
                    </button>
                  </span>
                  <span className="num">−{naira(off)}</span>
                </div>
              )}
              <div className="row">
                <span className="sub">Delivery</span>
                <span>{feeText}</span>
              </div>
              <div className="row co-total">
                <span>Total</span>
                <span className="num">
                  {naira(total)}
                  {plusDelivery ? ' + delivery' : ''}
                </span>
              </div>
            </div>
            {coupon && off === 0 && (
              <p className="note co-code-note">
                {coupon.code} is for orders of {naira(coupon.min_total)} or more.{' '}
                <button className="linkbtn" onClick={() => setCoupon(null)}>
                  Remove
                </button>
              </p>
            )}
            {shop.has_coupons && !coupon && (
              <div className="co-code">
                {codeOpen ? (
                  <>
                    <div className="co-code-row">
                      <input
                        aria-label="Discount code"
                        placeholder="Discount code"
                        value={codeIn}
                        onChange={(e) => setCodeIn(e.target.value.toUpperCase())}
                        onKeyDown={(e) => e.key === 'Enter' && applyCode()}
                        maxLength={20}
                        autoCapitalize="characters"
                        autoFocus
                      />
                      <button className="btn small" onClick={applyCode} disabled={codeBusy}>
                        {codeBusy ? 'Checking…' : 'Apply'}
                      </button>
                    </div>
                    {codeMsg && <p className="err">{codeMsg}</p>}
                  </>
                ) : (
                  <button className="linkbtn" onClick={() => setCodeOpen(true)}>
                    Have a discount code?
                  </button>
                )}
              </div>
            )}
            <div className="field co-shopnote">
              <label htmlFor="coNote">Note for {shop.name} (optional)</label>
              <textarea
                id="coNote"
                rows={2}
                maxLength={200}
                value={form.note}
                onChange={(e) => setForm({ ...form, note: e.target.value })}
                placeholder="e.g. Please wrap it as a gift"
              />
            </div>
          </section>
          <p className="fine-center">
            Signed in as {me} · <a href="/privacy">Privacy</a>
          </p>
          <div className="bottom-bar co-bar">
            {msg && (
              <p className="err" role="alert">
                {msg}
              </p>
            )}
            <div className="co-bar-row">
              <div className="co-bar-total">
                <span>Total</span>
                <strong className="num">{naira(total)}</strong>
                {plusDelivery && <span>+ delivery</span>}
              </div>
              <button className="btn" onClick={place} disabled={busy || !sub}>
                {busy ? 'Placing your order…' : 'Place order'}
              </button>
            </div>
          </div>
        </>
      )}
      <InboxToast inbox={inbox} />
    </Page>
  );
}
