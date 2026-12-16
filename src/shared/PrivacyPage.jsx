// /privacy: the privacy notice and the shop rules, in plain words.
import React from "react";
import { privacyEmail } from "../lib/database.js";
import { Page } from "./Page.jsx";
import { lastShop } from "../customer/myShops.js";

// Plain-language notice. Have it checked by a lawyer before a public launch (Nigeria Data Protection Act 2023).
export function PrivacyPage() {
  const contact = privacyEmail || "the ShopDesk owner";
  return (
    // Back: the page they came from, or the shop they were last in
    <Page
      title="Privacy and rules"
      back={lastShop() ? "/" + lastShop().slug : "/"}
    >
      <section className="card">
        <h2>Privacy notice</h2>
        <p className="note">
          <strong>What we keep.</strong> When you order, the shop receives your
          name, phone number, delivery address and what you ordered. Shops sign
          in with an email address. If you make an account, we keep your email,
          your order history, the delivery addresses you use (up to 10) and the
          details you choose to save; you can remove an address or delete your
          saved details any time from Account.
        </p>
        <p className="note">
          <strong>Deliveries.</strong> When your order goes out, you see the
          rider's name and phone number so you can reach them. It's hidden again
          two days after delivery. We never track where you are.
        </p>
        <p className="note">
          <strong>Chat and alerts.</strong> Messages you send in an order's chat
          are kept with the order and can't be edited or deleted. ShopDesk reads
          a chat when a problem or report about that order comes to us (and may
          write in it, as ShopDesk, while it decides a problem), or, with a
          recorded reason, to check a complaint or stop fraud. If you turn on
          alerts, we keep your phone's alert address until you sign out. If you
          haven't opened ShopDesk for 10 minutes after something happens, we
          email you what you missed, at most once every 30 minutes; every email
          has a link to stop them.
        </p>
        <p className="note">
          <strong>Why.</strong> Only to take, deliver and settle your order, and
          to stop fraud. We don't sell data and the order pages have no
          advertising trackers.
        </p>
        <p className="note">
          <strong>Who sees it.</strong> The shop you ordered from. ShopDesk
          staff see counts and shop details, not your details, unless a shop
          asks for help with an order or a report needs checking. Each time that
          happens it's recorded with the reason.
        </p>
        <p className="note">
          <strong>How long.</strong> Your name, phone number, address and map
          pin are removed from closed orders after about six months. The record
          that a sale happened stays for the shop's accounts. If a shop is
          removed, ShopDesk keeps a private copy of its orders and chats to
          settle disputes and stop fraud.
        </p>
        <p className="note">
          <strong>Your rights.</strong> You can ask to see, correct or delete
          your details. Write to {contact}. If your details are ever exposed,
          the Nigeria Data Protection Commission is told within 72 hours, as the
          law requires.
        </p>
      </section>
      <section className="card" id="rules">
        <h2>Shop rules</h2>
        <ol className="steps">
          <li>Sell real goods you have or can get, at the price shown.</li>
          <li>
            Nothing damaged, fake, expired or used sold as new. What you send
            must match the photos and the description.
          </li>
          <li>
            Don't take money without delivering. Refund any cancelled order.
          </li>
          <li>
            Use customers' details only for their orders. Don't add them to
            broadcasts without asking.
          </li>
          <li>Nothing illegal, counterfeit or dangerous.</li>
          <li>
            Keep your account details correct so customers pay the right person.
          </li>
          <li>Only ask customers to pay into the account on their order.</li>
          <li>
            On an order paid online, a refund goes back to the customer by
            itself and comes off your next online sales; until it's cleared,
            your customers pay online only.
          </li>
          <li>
            On an order paid to your account, when ShopDesk decides a refund,
            pay it within 48 hours and add the transfer receipt, or your page
            pauses until you do.
          </li>
          <li>
            Once an order is paid it can't be cancelled. Send a paid delivery
            order within 7 days: one paid online and not sent by then is
            cancelled and the customer refunded.
          </li>
          <li>Tell customers why you cancel an unpaid order.</li>
          <li>Be respectful in chat. No insults, threats or pressure.</li>
        </ol>
        <p className="note">
          <strong>Flags.</strong> Every complaint ShopDesk decides against a
          shop, and every return it doesn't collect in time, is a flag. The
          first is a warning, the second a final warning. Three flags in 90 days
          close the shop's page until ShopDesk reviews it, and a shop can be
          closed for good.
        </p>
        <p className="note">
          A customer can report a shop from its order page, or report a message
          by tapping it in the chat.
        </p>
      </section>
      <section className="card" id="customers">
        <h2>Customer rules</h2>
        <ol className="steps">
          <li>
            Pay for your order in full within 48 hours. After that it's
            cancelled for you, and the items go back on sale.
          </li>
          <li>Only tap "I've sent the money" after you've sent it.</li>
          <li>
            Report real problems only, with a photo when something is wrong,
            damaged or missing.
          </li>
          <li>
            Keep the item and its packaging until the problem is settled. If the
            shop asks for it back, hand it over.
          </li>
          <li>Be respectful in chat: no insults, threats or pressure.</li>
        </ol>
        <p className="note">
          A false complaint counts against you: two decided against you in 90
          days pause your reporting, and three block your account. A shop can
          report a rude message by tapping it in the chat.
        </p>
      </section>
      <section className="card" id="problems">
        <h2>If something goes wrong with an order</h2>
        <ol className="steps">
          <li>
            The customer reports it on the order page, up to 3 days after
            delivery, with a photo.
          </li>
          <li>The shop has 48 hours to refund, send it again, or explain.</li>
          <li>
            Damaged or wrong item? The shop can ask for it back first. The shop
            arranges and pays the pickup within 3 days, and refunds once it has
            the item. Not collected in 3 days, the customer is refunded and
            keeps it. A customer who won't hand it back gets no refund.
          </li>
          <li>
            Not sorted? The customer asks ShopDesk to decide. If the shop
            doesn't answer in 48 hours, it comes to ShopDesk by itself.
          </li>
          <li>
            ShopDesk reads the order's chat and photos, may ask both of you
            questions in that chat, and decides within 48 hours.
          </li>
          <li>
            Paid online? The refund goes straight back to the customer's card or
            account (banks take 1 to 7 working days to show it), and the shop
            pays ShopDesk back from its next online sales.
          </li>
          <li>
            Paid to the shop's account? The shop has 48 hours to send the refund
            and add the receipt, or its page stops taking orders until it does.
          </li>
          <li>
            The card fee and ShopDesk's fee on an online payment are not
            refunded.
          </li>
        </ol>
      </section>
    </Page>
  );
}
