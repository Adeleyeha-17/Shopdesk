// /help, the Help tab: the customer's recent orders with "Something wrong? Report a problem", short answers to what
// buyers and shop owners ask most (Buyers | Shops; /help#shops opens on Shops), and how to reach ShopDesk.
import React, { useEffect, useState } from "react";
import { supabase } from "../lib/database.js";
import { atText } from "../lib/dates.js";
import { useBusy } from "../lib/busy.js";
import { Page } from "../shared/Page.jsx";
import { CustomerTabs } from "./CustomerTabs.jsx";
import { useInbox, InboxToast } from "./inbox.jsx";
import { FollowShopDesk } from "../shared/Social.jsx";

// the same rules as docs/rules.md, in buyers' words
const FOR_BUYERS = [
  [
    "How do I pay for my order?",
    'Online, on your order page: by card or bank transfer, and your payment is confirmed by itself. Some shops also take a transfer straight to the account shown on your order: put the order code in the transfer note, tap "I\'ve sent the money", and the shop confirms once it arrives. Only ever pay to the account on your order.',
  ],
  [
    "What if I don't pay straight away?",
    "An unpaid order waits for 48 hours, and we remind you before it ends. After that it cancels itself and the items go back on sale. You can also cancel it yourself before you pay.",
  ],
  [
    "How much is delivery, and who pays it?",
    "Each shop decides. Some deliver for free; others add a delivery fee or a courier's price, and you see it on your order before you pay. You can also choose to pick up from the shop.",
  ],
  [
    "Something is wrong with my order. What do I do?",
    "Open the order and tap Report a problem, up to 3 days after it arrives. Add photos for a wrong, damaged or missing item. The shop has 48 hours to refund you, send it again or explain. If it is not sorted, ask ShopDesk to decide, and we decide within 48 hours. If you paid online, a refund goes straight back to your card or account.",
  ],
  [
    "The shop wants the item back. What do I do?",
    "For a damaged or wrong item, the shop can ask for it back before refunding. Keep it and its packaging ready: the shop arranges and pays the pickup. You are refunded once it has the item, or anyway if it isn't collected within 3 days. If you'd rather keep it, tap Keep it on your order, and there is no refund.",
  ],
  [
    "How do I get a receipt?",
    "Once the shop confirms your payment, tap Receipt at the top of your order. You can save it as a picture or share it.",
  ],
  [
    "Can I talk to the shop?",
    "Yes. Every order has a chat with the shop, from when you order until 7 days after it is done. Never pay to an account number someone sends in a chat if it is different from the one on your order.",
  ],
];

// and in shop owners' words
const FOR_SHOPS = [
  [
    "How do I start selling on ShopDesk?",
    "Open your shop with your email, add your products with photos and prices, and add the bank account customers pay into. ShopDesk checks every new shop before it goes live. Once you are approved, share your shop link anywhere you sell.",
  ],
  [
    "How much does ShopDesk cost?",
    "Nothing to open or keep a shop. There is no monthly plan, and your shop never closes for not paying. ShopDesk earns from a small fee on online payments, which the customer pays on top, and from ShopDesk Delivery.",
  ],
  [
    "How do customers pay me?",
    "Online: the customer pays on their order page, and the full price of the goods goes to your own bank account. The card fee and ShopDesk's fee are added on top for the customer. Or by transfer straight to your account: every order shows your account and an order code for the transfer note. When the money arrives, check your bank app, then tap Money in on the order. A screenshot is not proof of payment.",
  ],
  [
    "What if a customer doesn't pay?",
    "ShopDesk reminds them twice. An order not paid in 48 hours cancels itself and the items go back in stock. You can cancel an unpaid order yourself and tell the customer why.",
  ],
  [
    "How do delivery fees work?",
    "With ShopDesk Delivery, you pick a courier on each order and its price is added for the customer, who pays online. A rider collects from your door. Without it, you choose whether the customer pays delivery or you deliver for free; if the customer pays, you type the fee on each order before they pay.",
  ],
  [
    "A customer reported a problem. What now?",
    "Answer within 48 hours: refund, send it again, or explain in the order chat. If you and the customer cannot sort it out, ShopDesk reads the chat and photos and decides. On an order paid online, a refund goes back to the customer by itself and comes off your next online sales, with any delivery already paid to a courier for it. On an order paid to your account, if ShopDesk decides on a refund, pay it within 48 hours and add the transfer receipt, or your shop stops taking orders until you do.",
  ],
  [
    "Can I ask for a damaged or wrong item back?",
    "Yes. Answer with Ask for it back and the amount you'll refund. You arrange and pay the pickup within 3 days, then tap I got it back and the customer is refunded. Not collected in 3 days, the customer is refunded anyway and keeps it, and your shop gets a flag.",
  ],
  [
    "What are flags?",
    "Every complaint ShopDesk decides against your shop, and every return you don't collect in time, is a flag. The first is a warning and the second a final warning. Three flags in 90 days close your shop page until ShopDesk reviews it. Sell only goods in good condition, exactly as shown, and you won't get any.",
  ],
  [
    "What if I can't send a paid order?",
    "Once an order is paid it can't be cancelled, so only take orders you can fill. A delivery order paid online and not sent within 7 days is cancelled and the customer refunded by itself (you are reminded at 5 days), and the refund comes off your next online sales.",
  ],
  [
    "How do I reach ShopDesk?",
    "Open the ShopDesk chat on your Shop tab. You can send photos and short videos there.",
  ],
];

export function HelpPage() {
  const [orders, setOrders] = useState(null);
  const [uid, setUid] = useState(null);
  useEffect(() => {
    supabase.auth.getSession().then(({ data }) => {
      if (!data.session) return setOrders([]);
      setUid(data.session.user.id);
      supabase.rpc("my_orders").then(({ data: rows }) => setOrders(rows || []));
    });
  }, []);
  const inbox = useInbox(uid, { title: "Help" });
  // /help#shops opens on the shop owners' questions
  const [who, setWho] = useState(() =>
    window.location.hash === "#shops" ? "shops" : "buyers",
  );
  useBusy(orders === null);
  // the last few orders that reached them, newest first
  const recent = (orders || [])
    .filter((o) => o.status === "delivered" && o.done_at)
    .slice(0, 3);
  return (
    <Page
      title="Help"
      kind="me"
      tabs={
        <CustomerTabs
          active="help"
          unread={inbox.count}
          shopNews={inbox.shopCount}
        />
      }
    >
      <div className="help-hero">
        <h2>How can we help?</h2>
      </div>
      {recent.map((o) => {
        const reportBy = new Date(o.done_at).getTime() + 3 * 864e5;
        const canReport = !o.problem && Date.now() < reportBy;
        return (
          <section key={o.token} className="card boxed help-order">
            <a className="top-part" href={"/o/" + o.token}>
              <span className="dot-line" aria-hidden="true" />
              <div>
                <strong>{o.shop}</strong>
                <span className="sub">
                  {o.mode === "pickup" ? "Collected" : "Delivered"}{" "}
                  {atText(o.done_at)}
                </span>
              </div>
              <span className="order-id">{o.code}</span>
            </a>
            {o.problem ? (
              <a className="claim" href={"/o/" + o.token}>
                <span>You reported a problem with this order.</span>
                <strong>See it</strong>
              </a>
            ) : canReport ? (
              <a className="claim" href={"/o/" + o.token + "#report"}>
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
            <button
              aria-pressed={who === "buyers"}
              onClick={() => setWho("buyers")}
            >
              Buyers
            </button>
            <button
              aria-pressed={who === "shops"}
              onClick={() => setWho("shops")}
            >
              Shops
            </button>
          </div>
        </div>
        {(who === "shops" ? FOR_SHOPS : FOR_BUYERS).map(([q, a]) => (
          <details key={q}>
            <summary>{q}</summary>
            <p>{a}</p>
          </details>
        ))}
      </section>
      <a
        className="card boxed contact-row"
        href="mailto:info@shopdesk.com.ng?subject=Help%20with%20ShopDesk"
      >
        <span className="hist-mark" aria-hidden="true">
          <svg viewBox="0 0 24 24">
            <path d="M4 6h16v12H4zM4 7l8 6 8-6" />
          </svg>
        </span>
        <div>
          <strong>Still need help?</strong>
          <span className="sub" style={{ display: "block" }}>
            info@shopdesk.com.ng
          </span>
        </div>
      </a>
      <FollowShopDesk boxed />
      <InboxToast inbox={inbox} />
    </Page>
  );
}
