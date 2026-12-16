import React, { useEffect, useState } from 'react';
import { supabase } from '../lib/database.js';
import { atText } from '../lib/dates.js';
import { useBusy } from '../lib/busy.js';
import { Page } from '../shared/Page.jsx';
import { CustomerTabs } from './CustomerTabs.jsx';
import { useInbox, InboxToast } from './inbox.jsx';
import { FollowShopDesk } from '../shared/Social.jsx';

const FOR_BUYERS = [
  [
    'How do I pay?',
    'Pay online on your order page, by card or bank transfer. If the shop takes transfers, send the money only to the account shown on your order, then tap "I\'ve sent the money".',
  ],
  [
    'How much is delivery?',
    'Each shop sets its own price. You see the delivery fee on your order before you pay. You can also pick up from the shop.',
  ],
  [
    'How do I track my order?',
    'Open your order and tap Track order. You see each step, and the rider’s name and phone number once it is on the way.',
  ],
  [
    'Something is wrong with my order',
    'Open the order and tap Report a problem within 3 days of delivery. Add photos. The shop has 48 hours to sort it out. If it doesn’t, ShopDesk decides.',
  ],
  [
    'The shop wants the item back',
    'Keep the item and its packaging ready. The shop arranges the pickup and refunds you once it has the item. If it isn’t collected within 3 days, you are refunded anyway.',
  ],
  [
    'Can I talk to the shop?',
    'Yes. Every order has a chat with the shop. Never pay to an account number sent in a chat if it differs from the one on your order.',
  ],
];

const FOR_SHOPS = [
  [
    'How do I start selling?',
    'Open your shop with your email, add your bank account and a photo of your ID. Once ShopDesk approves your shop, add products and share your link.',
  ],
  ['Does it cost anything?', 'No. Opening and keeping a shop on ShopDesk is free.'],
  [
    'How do customers pay me?',
    'Online payments go to your bank account. For transfers, check your bank app first, then tap Money in on the order. A screenshot is not proof of payment.',
  ],
  [
    'How does delivery work?',
    'Pick a courier on the order and a rider collects from you. The delivery price is added to the customer’s bill.',
  ],
  [
    'A customer reported a problem',
    'Reply within 48 hours: refund, send it again or explain in the order chat. If you can’t agree, ShopDesk decides.',
  ],
  [
    'What are flags?',
    'You get a flag when ShopDesk decides a complaint against you, or when you don’t collect a return in time. Three flags in 90 days close your shop until ShopDesk reviews it.',
  ],
];

export function HelpPage() {
  const [orders, setOrders] = useState(null);
  const [uid, setUid] = useState(null);
  useEffect(() => {
    supabase.auth.getSession().then(({ data }) => {
      if (!data.session) return setOrders([]);
      setUid(data.session.user.id);
      supabase.rpc('my_orders').then(({ data: rows }) => setOrders(rows || []));
    });
  }, []);
  const inbox = useInbox(uid, { title: 'Help' });
  const [who, setWho] = useState(() => (window.location.hash === '#shops' ? 'shops' : 'buyers'));
  useBusy(orders === null);
  const recent = (orders || []).filter((o) => o.status === 'delivered' && o.done_at).slice(0, 3);
  return (
    <Page title="Help" kind="me" tabs={<CustomerTabs active="help" unread={inbox.count} shopNews={inbox.shopCount} />}>
      <div className="help-hero">
        <h2>How can we help?</h2>
      </div>
      {recent.map((o) => {
        const reportBy = new Date(o.done_at).getTime() + 3 * 864e5;
        const canReport = !o.problem && Date.now() < reportBy;
        return (
          <section key={o.token} className="card boxed help-order">
            <a className="top-part" href={'/o/' + o.token}>
              <span className="dot-line" aria-hidden="true" />
              <div>
                <strong>{o.shop}</strong>
                <span className="sub">
                  {o.mode === 'pickup' ? 'Collected' : 'Delivered'} {atText(o.done_at)}
                </span>
              </div>
              <span className="order-id">{o.code}</span>
            </a>
            {o.problem ? (
              <a className="claim" href={'/o/' + o.token}>
                <span>You reported a problem with this order.</span>
                <strong>See it</strong>
              </a>
            ) : canReport ? (
              <a className="claim" href={'/o/' + o.token + '#report'}>
                <span>Something wrong with your order?</span>
                <strong>Report a problem</strong>
              </a>
            ) : null}
          </section>
        );
      })}
      <section className="card boxed faq">
        <div className="faq-title">Common questions</div>
        <div className="faq-who">
          <div className="seg wide" role="group" aria-label="Questions from">
            <button aria-pressed={who === 'buyers'} onClick={() => setWho('buyers')}>
              Buyers
            </button>
            <button aria-pressed={who === 'shops'} onClick={() => setWho('shops')}>
              Shops
            </button>
          </div>
        </div>
        {(who === 'shops' ? FOR_SHOPS : FOR_BUYERS).map(([q, a]) => (
          <details key={q}>
            <summary>{q}</summary>
            <p>{a}</p>
          </details>
        ))}
      </section>
      <a className="card boxed contact-row" href="mailto:info@shopdesk.com.ng?subject=Help%20with%20ShopDesk">
        <span className="hist-mark" aria-hidden="true">
          <svg viewBox="0 0 24 24">
            <path d="M4 6h16v12H4zM4 7l8 6 8-6" />
          </svg>
        </span>
        <div>
          <strong>Still need help?</strong>
          <span className="sub" style={{ display: 'block' }}>
            info@shopdesk.com.ng
          </span>
        </div>
      </a>
      <FollowShopDesk boxed />
      <InboxToast inbox={inbox} />
    </Page>
  );
}
