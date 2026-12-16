import React, { useEffect, useRef, useState } from 'react';
import { supabase } from '../lib/database.js';
import { allCarts } from './cart.js';
import { TabIcon } from '../shared/TabIcon.jsx';

const countAll = () =>
  allCarts().reduce((a, c) => a + Object.values(c.items).reduce((b, q) => b + (q > 0 ? q : 0), 0), 0);

function useCartCount() {
  const [n, setN] = useState(countAll);
  useEffect(() => {
    const f = () => setN(countAll());
    f();
    window.addEventListener('shopdesk-cart', f);
    window.addEventListener('storage', f);
    return () => {
      window.removeEventListener('shopdesk-cart', f);
      window.removeEventListener('storage', f);
    };
  }, []);
  return n;
}

const runsShop = {};
function useRunsShop(email) {
  const [v, setV] = useState(() => runsShop[email] || false);
  useEffect(() => {
    if (!email) return setV(false);
    if (email in runsShop) return setV(runsShop[email]);
    let alive = true;
    supabase.rpc('my_account').then(({ data, error }) => {
      if (error) return;
      runsShop[email] = !!(data && data.vendor);
      if (alive) setV(runsShop[email]);
    });
    return () => {
      alive = false;
    };
  }, [email]);
  return v;
}

function useEmail() {
  const [email, setEmail] = useState('');
  useEffect(() => {
    supabase.auth.getSession().then(({ data }) => setEmail((data.session && data.session.user.email) || ''));
    const { data } = supabase.auth.onAuthStateChange((_e, s) => setEmail((s && s.user.email) || ''));
    return () => data.subscription.unsubscribe();
  }, []);
  return email;
}

export function CustomerTabs({ active, unread = 0, shopNews = 0 }) {
  const inCart = useCartCount();
  const email = useEmail();
  const ownsShop = useRunsShop(email);
  const was = useRef(inCart);
  const [bump, setBump] = useState(0);
  useEffect(() => {
    if (inCart > was.current) setBump((b) => b + 1);
    was.current = inCart;
  }, [inCart]);
  const carts = allCarts();

  const tabs = [
    ['shops', 'Shops', '/shops'],
    ['orders', 'Orders', '/orders'],
    ['cart', 'Cart', carts.length === 1 ? '/' + carts[0].slug + '/cart' : '/carts'],
    ['help', 'Help', '/help'],
    ownsShop ? ['myshop', 'My shop', '/'] : ['account', 'Account', '/account'],
  ];
  const letter = (email.trim()[0] || '').toUpperCase();
  return (
    <nav className="tabs" aria-label="ShopDesk">
      <div className="tabs-in five" style={{ gridTemplateColumns: `repeat(${tabs.length}, 1fr)` }}>
        {tabs.map(([k, label, href]) => (
          <a key={k} className="tab" href={href} data-move="none" aria-current={active === k ? 'page' : undefined}>
            {k === 'account' && letter ? (
              <span className="tab-letter" aria-hidden="true">
                <b>{letter}</b>
              </span>
            ) : (
              <TabIcon name={k === 'myshop' ? 'shop' : k} on={active === k} />
            )}
            {label}
            {k === 'shops' && shopNews > 0 && (
              <span className="badge" aria-label={shopNews + ' new from shops'}>
                {shopNews > 9 ? '9+' : shopNews}
              </span>
            )}
            {k === 'orders' && unread > 0 && (
              <span className="badge" aria-label={unread + ' new'}>
                {unread > 9 ? '9+' : unread}
              </span>
            )}
            {k === 'cart' && inCart > 0 && (
              <span key={bump} className={'badge ink' + (bump ? ' bump' : '')} aria-label={inCart + ' in the cart'}>
                {inCart > 99 ? '99+' : inCart}
              </span>
            )}
          </a>
        ))}
      </div>
    </nav>
  );
}
