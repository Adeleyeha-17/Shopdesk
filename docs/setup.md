# Setup

This guide takes a new Supabase project to a working ShopDesk backend. Steps 1 to 3 are required; the rest add notifications and email.

## 1. Create the database

1. In the Supabase dashboard, open **SQL Editor → New query**.
2. Paste the whole of `supabase/schema.sql` and run it.

The script is idempotent: it can be run again at any time. A database created from an older version of the schema is brought up to date either by running `schema.sql` again or by running the files in `supabase/updates/` in order.

`schema.sql` creates the two storage buckets as well: `product-photos` (public) and `order-photos` (private).

## 2. Configure the app

Copy `.env.example` to `.env` and set `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` (the publishable key) and `VITE_PRIVACY_EMAIL`. The secret key must never appear in this file or anywhere in the client.

## 3. Create the admin account

1. Start the app and sign in once with the admin's email address. This creates the account.
2. In `supabase/owner-lock.sql`, replace `you@example.com` with that address and run the file in the SQL Editor.

The owner lock makes that account the only admin: `is_admin()` is pinned to its id, and a trigger refuses any other row in `admins`. Run `owner-lock.sql` again after every full run of `schema.sql`.

The admin console is at `/admin`. It has its own sign-in and never creates accounts.

## 4. Authentication

- **Authentication → URL Configuration:** set the Site URL to the production origin and add `https://<domain>/**` and `http://localhost:5173/**` as redirect URLs.
- **Authentication → Emails → SMTP Settings:** configure a custom SMTP sender. Supabase's built-in sender is limited to a few emails per hour.
- **Authentication → Emails → Templates:** use `supabase/email/sign-in-code.html` for *Magic link or OTP* and `supabase/email/welcome-code.html` for *Confirm sign up*.
- **Authentication → Rate Limits:** raise the hourly email limit to match expected sign-ins.

## 5. Push notifications

1. **Edge Functions → Deploy a new function**, named `push`, with the contents of `supabase/functions/push/index.ts`.
2. In the function's settings, turn **Enforce JWT verification** off. The function needs no API keys: it reaches the database through `SUPABASE_DB_URL`. It generates its VAPID key pair on first use.

Devices that enable alerts in the app receive a push for each event. Open pages update through Supabase Realtime.

## 6. Scheduled jobs

Enable the **pg_cron** and **pg_net** extensions (**Database → Extensions**), then run `schema.sql` once more. It registers these jobs:

| Job | Schedule | Purpose |
|---|---|---|
| `shopdesk-tidy` | every 10 minutes | Cancels orders unpaid for 48 hours and returns their stock; closes refunds left unanswered for 48 hours |
| `shopdesk-email` | every 5 minutes | Asks the `push` function to send email digests that are due |
| `shopdesk-money` | every 10 minutes | Warns shops about paid delivery orders not sent after 3 days and cancels and refunds them at 5; flags couriers that haven't picked up a day after booking; asks the `money` function to send waiting refunds |

The email job posts to the project's own function URL. When setting up a different Supabase project, update that URL in the scheduling block at the end of `schema.sql`.

Without the extensions the same work still runs opportunistically whenever a shop opens its app or an order is placed.

## 7. Email digests

When something happens and the recipient has not opened ShopDesk for 10 minutes, they receive one email listing what they missed. Limits: one email per 30 minutes, 10 per day, nothing older than 24 hours. Every email carries a one-click unsubscribe link.

Set these secrets under **Edge Functions → Secrets**:

| Secret | Value |
|---|---|
| `SMTP_HOST` | SMTP server (defaults to Gmail's when omitted) |
| `SMTP_PORT` | Optional, defaults to `465`. The server must accept implicit TLS |
| `SMTP_USER` | Mailbox username |
| `SMTP_PASS` | Mailbox password |
| `EMAIL_FROM` | Optional sender address, defaults to `SMTP_USER` |

The sending domain should have valid SPF and DKIM records.

## 8. Pay online and ShopDesk Delivery

Both are off until switched on in **Admin → Payments & delivery**, and the app hides them while they are off.

- **Pay online (Paystack).** The customer pays once on the order page. The goods money settles to the shop's own bank account through a Paystack subaccount, created from the bank details the shop already gave (OPay, Moniepoint, Kuda or PalmPay). When the order goes with ShopDesk Delivery, the delivery fee goes to ShopDesk's Paystack balance in the same payment. ShopDesk never holds a shop's money. The card fee and ShopDesk's own fee (₦50 by default, set in Admin) are added on top. The card fee covers whichever gateway costs more: Paystack's (1.5% + ₦100, the ₦100 waived under ₦2,500, at most ₦2,000) or Flutterwave's (2%, at most ₦2,000, plus 7.5% VAT and ₦50 stamp duty from ₦10,000). Both are for the customer who chooses to pay online, so the shop gets the full amount; paying the shop by transfer stays free. Admin can change who pays the card fee.
- **ShopDesk Delivery (Shipbubble).** ShopDesk has the one courier account and pays couriers from its Shipbubble wallet. A shop gets courier prices on a new order, picks one (its price becomes the delivery fee, plus the margin set in Admin), and books the pickup once the order is paid and packed. The shop and the customer follow the delivery on the order. ShopDesk Delivery orders are always paid online.

Setup:

1. Run the updates in order, `supabase/updates/016.sql` to `039.sql` (020 removes the monthly plan and invites; 021 makes every payment full and adds visitor alerts; 022 adds the ShopDesk chat and "I want this"; 023 adds videos to the ShopDesk chat, in a private `chat-videos` bucket; 024 puts the full link in the approval message; 025 adds ShopDesk's 48-hour decision, ShopDesk in the order chat while it decides, and Admin → Customers; 026 lets shop owners buy from other shops and shows their buying in the Sales tab; 027 adds product descriptions, receipts for paid orders and customers' payment reminders; 028 brings each shop's last-active time up to date; 029 adds saved delivery addresses and Buy again; 030 reserves the link names carts, legal, terms and prohibited; 031 adds test shops for paying online; 032 adds discount codes, the sale banner, notes for the shop, pay links and receipt emails; 033 adds Monnify and Flutterwave beside Paystack; 039 makes the card fee cover Flutterwave's charges; 042 sends refunds back by themselves and watches couriers), or the full `schema.sql`.
2. **Edge Functions → Deploy a new function**, named `money`, with the contents of `supabase/functions/money/index.ts`. Turn **Enforce JWT verification** off: the function checks who is asking itself, and the webhooks carry no sign-in.
3. Set these secrets under **Edge Functions → Secrets**. Use test keys while testing and swap in live keys once the accounts are approved:

| Secret | Value |
|---|---|
| `PAYSTACK_SECRET_KEY` | Paystack secret key (`sk_test_…`, later `sk_live_…`) |
| `SHIPBUBBLE_API_KEY` | Shipbubble API key (`sb_sandbox_…`, later `sb_prod_…`) |
| `MONNIFY_API_KEY` | Monnify API key (`MK_TEST_…`, later `MK_PROD_…`), from **Developer → API Keys & Contracts** |
| `MONNIFY_SECRET_KEY` | Monnify secret key, from the same page |
| `MONNIFY_CONTRACT_CODE` | Monnify contract code, from the same page |
| `FLW_SECRET_KEY` | Flutterwave secret key (`FLWSECK_TEST-…`, later `FLWSECK-…`), from **Settings → API Keys** |
| `FLW_WEBHOOK_HASH` | Any long random text; put the same text in Flutterwave's webhook **Secret hash** |

Monnify and Flutterwave are optional: leave their secrets out and they stay off.

4. Set the webhook URLs:
   - Paystack (**Settings → API Keys & Webhooks**): `https://<project>.supabase.co/functions/v1/money?hook=paystack`
   - Shipbubble (**Settings → Webhooks**): `https://<project>.supabase.co/functions/v1/money?hook=shipbubble`
   - Monnify (**Developer → Webhook URLs**, Transaction completion): `https://<project>.supabase.co/functions/v1/money?hook=monnify`
   - Flutterwave (**Settings → Webhooks**): `https://<project>.supabase.co/functions/v1/money?hook=flutterwave`

   A Monnify or Flutterwave message alone never marks an order paid: the function asks the gateway about the payment first.
5. In Paystack, leave **Settings → Preferences → Pass fees to customers** off, and in Flutterwave set **Settings → Business preference → Fee settings → Transaction fees** to **Charge me for this**: the money function already adds the fee, so the customer sees one total everywhere. In Flutterwave also add the company's bank account under **Settings → Settlement accounts** (ShopDesk's share settles there) and turn on **Enable webhook retries** under **Settings → Webhooks**.
6. Top up the Shipbubble wallet, then switch each one on in **Admin → Payments & delivery**. The page shows whether the keys are test or live and the wallet balance.
7. Under **Ways to pay online** on the same page, switch on each gateway that has keys. Customers only choose **Bank transfer**, **Card** or **Direct to shop**; the money function starts the payment with the first gateway that works, in the page's order, and moves to the next if one is down.

Each gateway pays the shop's share straight into the shop's own bank account, and ShopDesk's share (delivery, fees) to ShopDesk: Paystack with a subaccount, Monnify with a sub account and a split on each payment, Flutterwave with a subaccount and a flat split. ShopDesk makes the shop's account at each gateway the first time a customer pays that shop that way. Monnify turns on sub accounts and split payments for a business only when asked: email Monnify support from the business account before switching Monnify on.

Testing Pay online before going live: with a test key (`sk_test_…`), only **test shops** can be paid online, and the account-name check on the shop form is off. Mark a shop with **Make test shop** on its page in Admin: it can be paid online even while Pay online is off for everyone, and it stays out of Shops near you. Pay with the gateway's test card on its checkout page; test shops can try every gateway that has keys. When the live key is in, take the mark off (**Stop testing**) and switch Pay online on.

**Refunds.** On an order paid online, a refund goes back to the customer through the gateway that took the payment, with nobody sending it by hand: when the shop answers a problem (a bad, wrong or missing item) with Refund, when Admin decides a problem for the customer, and when a paid delivery order isn't sent within 5 days. A shop can't cancel an order once it's paid. ShopDesk sends it from its own gateway balance, and the part that had reached the shop comes off the shop's next online sales (until then its customers can only pay online). The card fee and ShopDesk's fee are not refunded. Keep some money in the Flutterwave (and Paystack) balance for refunds: a refund the gateway refuses shows as Failed under **Admin → Payments & delivery → Refunds**, with **Try again**, and you are alerted. Orders paid straight to the shop's account are refunded by the shop, as before.

**Couriers.** Customers hear when a rider is assigned, when the parcel is picked up and when it is out for delivery. A booking not picked up a day later is flagged to the shop and to you: chase it with Shipbubble support (they can only cancel bookings made for a later day). A courier is never booked for more than the customer paid for delivery, so ShopDesk Delivery never costs you money. A courier that cancels before pickup puts the order back with the shop to book again; one that brings the parcel back keeps what it was paid, so the shop sends it with its own rider.

The money function's checks run in `tests/functions/money.mjs` (after `tests/db/run.sh`), with Paystack, Monnify, Flutterwave, Shipbubble and sign-in faked.

## 9. Hardening checklist

- Enable two-factor authentication on the Supabase account and on the admin's mailbox.
- Disable the legacy JWT-based API keys (**Project Settings → API Keys**). ShopDesk uses only the publishable key.
- Run `select purge_customer_details(180);` monthly to remove customer details from old orders.
