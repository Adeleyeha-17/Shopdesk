import React, { useEffect, useRef, useState } from 'react';
import { configured } from './lib/database.js';
import { flushSync } from 'react-dom';
import { keepLinksInApp } from './lib/helpers.js';
import {
  currentPath,
  direction,
  keepSpot,
  nowShowing,
  spotOf,
  startHistory,
  takeSlide,
  transition,
} from './lib/motion.js';
import { VendorApp } from './vendor/VendorApp.jsx';
import { AdminApp } from './admin/AdminApp.jsx';
import { RatingsPage } from './customer/RatingsPage.jsx';
import { ShopPage } from './customer/ShopPage.jsx';
import { RiderPage } from './rider/RiderPage.jsx';
import { OrderPage } from './customer/OrderPage.jsx';
import { PayLinkPage } from './customer/PayLinkPage.jsx';
import { TrackPage } from './customer/TrackPage.jsx';
import { MyOrdersPage } from './customer/MyOrdersPage.jsx';
import { OrderHistoryPage } from './customer/OrderHistory.jsx';
import { HelpPage } from './customer/HelpPage.jsx';
import { CartsPage } from './customer/Carts.jsx';
import { ShopsPage } from './customer/ShopsPage.jsx';
import { PrivacyPage } from './shared/PrivacyPage.jsx';
import { LegalPage, TermsPage, ProhibitedPage } from './shared/LegalPages.jsx';
import { AccountPage } from './customer/AccountPage.jsx';
import { EmailOffPage } from './shared/EmailOffPage.jsx';
import { LoadingBar } from './shared/LoadingBar.jsx';

export function App() {
  return (
    <>
      <LoadingBar />
      <Pages />
    </>
  );
}

function Pages() {
  const [path, setPath] = useState(currentPath);
  const shown = useRef(path);
  useEffect(() => {
    startHistory();
    const f = (e) => {
      const next = currentPath();
      const prev = shown.current;
      shown.current = next;
      if (e.fromApp || next === prev) {
        setPath(next);
        return;
      }
      const asked = takeSlide();
      keepSpot();
      nowShowing(e.state && e.state.k);
      const spot = spotOf(e.state);
      const after = () => window.scrollTo(0, spot || 0);
      if (asked || e.hasUAVisualTransition === false)
        transition(() => setPath(next), asked || direction(prev, next), after);
      else {
        flushSync(() => setPath(next));
        after();
      }
    };
    window.addEventListener('popstate', f);
    const stopLinks = keepLinksInApp();
    return () => {
      window.removeEventListener('popstate', f);
      stopLinks();
    };
  }, []);
  if (!configured) {
    return (
      <div className="app">
        <main>
          <div className="center">
            <h2>Almost there</h2>
            <p className="note">
              This copy of ShopDesk isn't connected to a database yet. Copy <strong>.env.example</strong> to{' '}
              <strong>.env</strong>, fill in your Supabase Project URL and anon key, then restart{' '}
              <code>npm run dev</code>.
            </p>
          </div>
        </main>
      </div>
    );
  }
  const p = path.split(/[?#]/)[0].replace(/\/+$/, '') || '/';
  if (p === '/') return <VendorApp />;
  if (p === '/admin') return <AdminApp />;
  if (p === '/privacy') return <PrivacyPage />;
  if (p === '/shops') return <ShopsPage />;
  if (p === '/legal') return <LegalPage />;
  if (p === '/terms') return <TermsPage />;
  if (p === '/prohibited') return <ProhibitedPage />;
  if (p === '/orders') return <MyOrdersPage />;
  if (p === '/account') return <AccountPage />;
  const acc = p.match(/^\/account\/(details|addresses|preferences)$/);
  if (acc) return <AccountPage section={acc[1]} />;
  if (p === '/carts' || p === '/orders/carts') return <CartsPage />;
  if (p === '/orders/history') return <OrderHistoryPage />;
  if (p === '/help') return <HelpPage />;
  if (p === '/email-off') return <EmailOffPage />;
  const o = p.match(/^\/o\/([0-9a-f-]{36})$/i);
  if (o) return <OrderPage token={o[1]} />;
  const tr = p.match(/^\/track\/([0-9a-f-]{36})$/i);
  if (tr) return <TrackPage token={tr[1]} />;
  const pl = p.match(/^\/pay\/([0-9a-f-]{36})$/i);
  if (pl) return <PayLinkPage token={pl[1]} />;
  const rider = p.match(/^\/r\/([0-9a-f-]{36})$/i);
  if (rider) return <RiderPage token={rider[1]} />;
  const r = p.match(/^\/([a-z0-9-]{3,30})\/ratings$/i);
  if (r) return <RatingsPage slug={r[1].toLowerCase()} />;
  const s = p.match(/^\/([a-z0-9-]{3,30})(?:\/(cart|checkout))?$/i);
  if (s) return <ShopPage slug={s[1].toLowerCase()} step={s[2] ? s[2].toLowerCase() : 'shop'} />;
  return (
    <div className="app">
      <main>
        <div className="center">
          <h2>Page not found</h2>
          <p className="note">Check the link and try again.</p>
        </div>
      </main>
    </div>
  );
}
