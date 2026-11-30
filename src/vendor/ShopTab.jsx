// The Shop tab: the shop's order link, the chat with ShopDesk, buying from other shops (with the same account),
// ShopDesk Delivery and paying online (once switched on), its sale banner and discount codes, its details, its rules (payment and delivery) and sign out.
import React, { useState } from 'react';
import { supabase } from '../lib/database.js';
import { signOut } from '../lib/alerts.js';
import { EmailSwitch } from '../shared/EmailSwitch.jsx';
import { ThemePicker } from '../shared/ThemePicker.jsx';
import { errText, copyText } from '../lib/helpers.js';
import { ShopFields, checkShop, shopRow } from './shopForm.jsx';
import { MoneyCards } from './MoneyCards.jsx';
import { Promotions } from './Promotions.jsx';
import { Announce } from './Announce.jsx';
import { FollowShopDesk } from '../shared/Social.jsx';
import { ShopDeskCard } from './ShopDeskChat.jsx';
import { VerifyCard } from './Verify.jsx';
import { markShared } from './GetStarted.jsx';
import { TabIcon } from '../shared/TabIcon.jsx';

export function ShopTab({ shop, data, reloadShop, say, email, openDesk, deskUnread, unread }) {
  const buyNews = (unread && unread.others) || 0; // news on orders this shop owner placed with other shops
  const [v, setV] = useState({ ...shop, slugTouched: true });
  const [err, setErr] = useState('');
  const link = `${window.location.origin}/${shop.slug}`;
  async function save() {
    const bad = checkShop(v);
    if (bad) {
      setErr(bad);
      return;
    }
    const { error } = await supabase.from('shops').update(shopRow(v)).eq('id', shop.id);
    if (error)
      setErr(
        /duplicate|unique|slug_reserved/i.test(error.message)
          ? 'That link name is taken. Try another.'
          : errText(error),
      );
    else {
      setErr('');
      say('Saved.');
      reloadShop();
    }
  }
  async function rule(patch) {
    const { error } = await supabase.from('shops').update(patch).eq('id', shop.id);
    if (error) say(errText(error));
    else {
      say('Rule saved.');
      reloadShop();
    }
  }
  const Choice = ({ on, title, sub, click }) => (
    <button className="choice" role="radio" aria-checked={on} onClick={click}>
      <strong>{title}</strong>
      <span>{sub}</span>
      <i aria-hidden="true" />
    </button>
  );
  return (
    <div className="wide-cols shop-cols">
      <section className="card">
        <h2>Your order link</h2>
        <div className="slip">
          <span className="mono">{link}</span>
          {shop.status !== 'active' && <span className="sub">Opens once ShopDesk approves you.</span>}
        </div>
        <div className="btns">
          <button
            className="btn small"
            onClick={() => {
              copyText(
                `Order from ${shop.name} here: ${link}?s=wa\nPick what you want and I see your order straight away.`,
                say,
                'WhatsApp message copied',
              );
              markShared(shop.id);
            }}
          >
            Copy WhatsApp message
          </button>
          <a
            className="btn small ghost"
            href={'/' + shop.slug}
            target="_blank"
            rel="noopener"
            onClick={() => markShared(shop.id)}
            style={{ textDecoration: 'none' }}
          >
            Open my order page
          </a>
        </div>
      </section>
      <ShopDeskCard unread={deskUnread} open={openDesk} />
      <VerifyCard shop={shop} reloadShop={reloadShop} say={say} />
      <section className="card">
        <a className="chat-toggle buy-row" href={buyNews ? '/orders' : '/shops'}>
          <span className="buy-mark" aria-hidden="true">
            <TabIcon name="cart" />
          </span>
          <strong>Buy from other shops</strong>
          {buyNews > 0 && <span className="badge">{buyNews > 9 ? '9+' : buyNews}</span>}
          <span className="sub" aria-hidden="true">
            ›
          </span>
        </a>
      </section>
      <MoneyCards shop={shop} reloadShop={reloadShop} say={say} />
      <Promotions shop={shop} reloadShop={reloadShop} say={say} />
      <Announce shop={shop} products={(data && data.products) || []} say={say} />
      <section className="card">
        <h2>Your shop</h2>
        <ShopFields v={v} set={setV} />
        {shop.status === 'active' && <p className="note">ShopDesk sees payment account changes.</p>}
        {err && <p className="err">{err}</p>}
        <button className="btn" onClick={save}>
          Save
        </button>
      </section>
      <section className="card">
        <h2>Your rules</h2>
        <p className="label">Delivery fee</p>
        <div className="choices" role="radiogroup" aria-label="Delivery fee">
          <Choice
            on={shop.delivery_paid_by === 'customer'}
            title="Customer pays delivery"
            sub="For each order you type in what the rider will collect. It's added to the customer's total before they pay."
            click={() => rule({ delivery_paid_by: 'customer' })}
          />
          <Choice
            on={shop.delivery_paid_by === 'vendor'}
            title="I cover delivery"
            sub="Customers see free delivery. There's no delivery fee to type in."
            click={() => rule({ delivery_paid_by: 'vendor' })}
          />
        </div>
      </section>
      <ThemePicker />
      <FollowShopDesk />
      <section className="card">
        <h2>Account</h2>
        <p className="note">Signed in as {email}.</p>
        <EmailSwitch />
        <div className="btns">
          <a className="btn small ghost" href="/help#shops" style={{ textDecoration: 'none' }}>
            Help
          </a>
          <a className="btn small ghost" href="/legal" style={{ textDecoration: 'none' }}>
            Terms and rules
          </a>
          <button className="btn small ghost" onClick={signOut}>
            Sign out
          </button>
        </div>
      </section>
    </div>
  );
}
