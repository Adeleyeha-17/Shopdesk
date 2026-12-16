-- ShopDesk database: run once in Supabase (SQL Editor → New query → paste all → Run).
-- Every shop's data is fenced off by row-level security: a vendor can only ever read or change their own shop.
-- Customers never read tables directly; they go through a few functions that return only what an order page needs.
-- The owner (you) gets counts and a shop list from admin functions, with no customer details unless a support
-- view is opened with a written reason, and every admin action is written to the audit log.
--
-- What's in this file, in order:
--   1. tables ............................ shops, products, orders, payments, reports, admins, audit log, settings, plans, notices, customers, problems,
--                                          chat messages, alerts, phones with alerts on, blocked customers, deleted shops' copies, email backup
--   2. upgrades .......................... extra columns for databases made with an older version of this file (order codes, packing ticks,
--                                          reports about an order or a message, refunds you order, cancel reasons)
--   3. helpers ........................... is_admin, my_shop_id, who you are (has_shop, has_shopped, my_account), shop_open,
--                                          order codes, problem state, money and time words, refund owed, chat open, alerts,
--                                          fair use (who may report, blocked accounts), tidy-up (unpaid orders, refunds)
--   4. row-level security ................ who may read or change which rows, and which columns
--   5. vetted shops ...................... log changes to name, link or bank details after approval
--   6. one email, one role ............... a shop's email can't shop; an email that has shopped can't open a shop
--      alerts ............................ what the other side hears when an order moves
--   7. customers ......................... shop page, place an order, the order page, I've sent the money, I've received it, my orders,
--                                          report a shop, report a problem, answer the shop, cancel an unpaid order
--      chat and alerts ................... send a message, report a message, mark as read, phones with alerts on,
--                                          the push sender's functions
--      email backup ...................... an email with what you missed when you haven't opened ShopDesk for 10 minutes
--   8. vendors ........................... delivery fee, confirm, packing checklist and photo, hand to rider, ready for pick-up, money in,
--                                          delivered, cancel, stock, answer a problem, refund sent
--   9. you, the admin .................... overview, vetting, suspend, close for good, delete a shop, support view, needs attention,
--                                          growth, shop page, plans, announcements, problems (with refunds), reports with their order, chats,
--                                          block a customer
--      records ........................... a private copy of any shop before it's deleted, find any order by its code
--  12. live updates ...................... new alerts and chat messages reach the app the moment they're written
--  13. tidy-up every 10 minutes .......... unpaid orders cancel after 48 hours; refunds with a receipt count as received after 48 hours;
--                                          the email backup goes out every 5 minutes; every hour, shop nudges and customers'
--                                          payment reminders
--  10. function rights ................... who may call which function
--  11. photos ............................ product photos (public), and order photos (private: packing, problem and chat photos)

create extension if not exists pgcrypto;

-- ---------- tables ----------
create table if not exists public.shops (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null unique references auth.users(id) on delete cascade,
  name text not null check (char_length(name) between 2 and 60),
  slug text not null unique check (slug ~ '^[a-z0-9-]{3,30}$'),
  bank text not null default 'OPay' check (char_length(bank) <= 30),
  account_number text not null default '' check (char_length(account_number) <= 20),
  account_name text not null default '' check (char_length(account_name) <= 60),
  whatsapp text not null default '' check (char_length(whatsapp) <= 20),
  allow_part_payment boolean not null default false, -- always false: every order is paid in full
  delivery_paid_by text not null default 'customer' check (delivery_paid_by in ('customer', 'vendor')),
  sells text not null default '' check (char_length(sells) <= 120),
  location text not null default '' check (char_length(location) <= 80),
  social text not null default '' check (char_length(social) <= 80),
  status text not null default 'pending' check (status in ('pending', 'active', 'suspended', 'banned', 'rejected')),
  reviewed_at timestamptz,
  review_note text not null default '' check (char_length(review_note) <= 300),
  details_changed_at timestamptz,
  accepted_rules_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  last_active_at timestamptz not null default now()
);

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 60),
  price integer not null check (price > 0 and price <= 100000000),
  stock integer not null default 0 check (stock >= 0),
  low_at integer not null default 2 check (low_at >= 0),
  photo_path text not null check (char_length(photo_path) between 5 and 200),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create index if not exists products_shop on public.products (shop_id);

create table if not exists public.orders (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  public_token uuid not null unique default gen_random_uuid(),
  customer_name text not null check (char_length(customer_name) between 1 and 60),
  customer_phone text not null default '' check (char_length(customer_phone) <= 20),
  mode text not null check (mode in ('delivery', 'pickup')),
  address text not null default '' check (char_length(address) <= 160),
  items_total integer not null check (items_total >= 0),
  delivery_fee integer check (delivery_fee >= 0 and delivery_fee <= 1000000),
  delivery_paid_by text not null check (delivery_paid_by in ('customer', 'vendor')),
  amount_paid integer not null default 0 check (amount_paid >= 0),
  status text not null default 'awaiting' check (status in ('awaiting', 'part', 'paid', 'out', 'delivered', 'cancelled')),
  customer_says_paid boolean not null default false,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  done_at timestamptz,
  customer_details_purged boolean not null default false
);
create index if not exists orders_shop_time on public.orders (shop_id, created_at desc);

create table if not exists public.order_items (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.orders(id) on delete cascade,
  product_id uuid references public.products(id) on delete set null,
  name text not null,
  price integer not null,
  qty integer not null check (qty between 1 and 99)
);
create index if not exists order_items_order on public.order_items (order_id);

create table if not exists public.payments (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.orders(id) on delete cascade,
  shop_id uuid not null references public.shops(id) on delete cascade,
  amount integer not null check (amount > 0),
  method text not null check (method in ('tap', 'alert', 'notification', 'online')),
  created_at timestamptz not null default now()
);
create index if not exists payments_shop_time on public.payments (shop_id, created_at desc);

create table if not exists public.reports (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  reason text not null check (char_length(reason) between 5 and 500),
  contact text not null default '' check (char_length(contact) <= 80),
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolved_note text
);

create table if not exists public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);

create table if not exists public.audit_log (
  id bigint generated always as identity primary key,
  actor uuid,
  action text not null,
  shop_id uuid,
  detail text not null default '',
  created_at timestamptz not null default now()
);

-- Running ShopDesk as a business: your settings (one row), vendors' plan payments to you, and notices to all vendors.
create table if not exists public.settings (
  id integer primary key default 1 check (id = 1),
  monthly_price integer not null default 0 check (monthly_price between 0 and 10000000),
  trial_days integer not null default 30 check (trial_days between 0 and 365),
  grace_days integer not null default 7 check (grace_days between 0 and 60),
  close_unpaid boolean not null default false,
  pay_bank text not null default '' check (char_length(pay_bank) <= 30),
  pay_account_number text not null default '' check (char_length(pay_account_number) <= 20),
  pay_account_name text not null default '' check (char_length(pay_account_name) <= 60),
  admin_whatsapp text not null default '' check (char_length(admin_whatsapp) <= 20),
  updated_at timestamptz not null default now()
);
insert into public.settings (id) values (1) on conflict (id) do nothing;
-- Invites (update 015): on or off, the free months for each side; which shop invited a shop, and when the reward was given.
alter table public.settings add column if not exists invites_on boolean not null default false;
alter table public.settings add column if not exists invite_months integer not null default 1 check (invite_months between 0 and 12);
alter table public.settings add column if not exists invited_months integer not null default 1 check (invited_months between 0 and 12);
alter table public.shops add column if not exists invited_by uuid references public.shops(id) on delete set null;
alter table public.shops add column if not exists invite_rewarded_at timestamptz;
create index if not exists shops_invited_by on public.shops (invited_by) where invited_by is not null;

create table if not exists public.plan_payments (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  amount integer not null check (amount between 0 and 100000000),
  months integer not null check (months between 1 and 24),
  note text not null default '' check (char_length(note) <= 200),
  paid_until timestamptz not null,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists plan_payments_shop on public.plan_payments (shop_id, created_at desc);

create table if not exists public.announcements (
  id bigint generated always as identity primary key,
  title text not null check (char_length(title) between 3 and 80),
  body text not null default '' check (char_length(body) <= 600),
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now()
);

-- Customers who make an account: their saved details for the next order. Their order history comes from orders.customer_id.
create table if not exists public.customers (
  user_id uuid primary key references auth.users(id) on delete cascade,
  name text not null default '' check (char_length(name) <= 60),
  phone text not null default '' check (char_length(phone) <= 20),
  address text not null default '' check (char_length(address) <= 160),
  updated_at timestamptz not null default now()
);

-- A customer's delivery addresses (home, office...), newest first at checkout. An address typed at checkout is saved
-- when the order is placed; the customer can add or remove them in Account. Up to 10 are kept (the oldest go).
create table if not exists public.customer_addresses (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  address text not null check (char_length(address) between 3 and 160),
  area text not null default '' check (char_length(area) <= 40),
  used_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create unique index if not exists customer_addresses_one on public.customer_addresses (user_id, lower(address));

-- Problems ("confirm or complain"): up to 3 days after delivery (or once the promised delivery time has passed) the customer
-- can report one problem with an order. The shop has 48 hours to answer: refund, send it again, or explain. The customer then
-- says it's sorted or asks ShopDesk (you) to decide. If the shop doesn't answer in 48 hours, it comes to you automatically.
--   status: open (waiting for the shop) -> answered (waiting for the customer) -> sorted, or with_shopdesk -> decided
create table if not exists public.problems (
  id bigint generated always as identity primary key,
  order_id bigint not null unique references public.orders(id) on delete cascade,
  shop_id uuid not null references public.shops(id) on delete cascade,
  customer_id uuid references auth.users(id) on delete set null,
  kind text not null check (kind in ('not_arrived', 'wrong_item', 'damaged', 'missing_item', 'other')),
  details text not null check (char_length(details) between 10 and 600),
  photos text[] not null default '{}' check (cardinality(photos) <= 3),
  status text not null default 'open' check (status in ('open', 'answered', 'with_shopdesk', 'sorted', 'decided')),
  reply text check (reply in ('refund', 'resend', 'explain', 'return')),
  reply_note text not null default '' check (char_length(reply_note) <= 600),
  reply_photos text[] not null default '{}' check (cardinality(reply_photos) <= 3),
  refund_amount integer check (refund_amount > 0),
  refund_received_at timestamptz,
  answered_at timestamptz,
  escalated_at timestamptz,
  escalated_by text check (escalated_by in ('customer', 'no_reply', 'shop')),
  decision text check (decision in ('customer', 'shop')),
  decision_note text not null default '' check (char_length(decision_note) <= 600),
  decided_at timestamptz,
  closed_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists problems_shop on public.problems (shop_id, created_at desc);
create index if not exists problems_customer on public.problems (customer_id, created_at desc);

-- Chat inside an order, between the shop and the customer who placed it. Nobody can edit or delete a message, so the chat is
-- the record if a problem comes to you. You read a chat only when the order has a problem with you, or a report.
create table if not exists public.messages (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.orders(id) on delete cascade,
  shop_id uuid not null references public.shops(id) on delete cascade,
  customer_id uuid references auth.users(id) on delete set null,
  sender text not null constraint messages_sender_check check (sender in ('shop', 'customer', 'shopdesk')),
  body text not null default '' check (char_length(body) <= 1000),
  photo text check (char_length(photo) <= 200),
  created_at timestamptz not null default now(),
  check (char_length(body) > 0 or photo is not null)
);
create index if not exists messages_order on public.messages (order_id, id);

-- Alerts: one row for each thing someone should hear about (a new order, money in, on its way, a message...).
-- The app shows them straight away; the push sender sends them to phones that turned alerts on.
create table if not exists public.notifications (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  order_id bigint references public.orders(id) on delete cascade,
  kind text not null check (char_length(kind) <= 30),
  title text not null check (char_length(title) <= 120),
  body text not null default '' check (char_length(body) <= 300),
  url text not null default '/' check (char_length(url) <= 200),
  created_at timestamptz not null default now(),
  read_at timestamptz,
  pushed_at timestamptz,
  emailed_at timestamptz
);
create index if not exists notifications_user on public.notifications (user_id, id desc);
create index if not exists notifications_email_wait on public.notifications (created_at) where emailed_at is null and read_at is null;
create index if not exists notifications_unpushed on public.notifications (id) where pushed_at is null;

-- Phones that turned alerts on (web push), and the key ShopDesk signs alerts with. Only the push sender reads these.
create table if not exists public.push_subs (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null unique check (endpoint ~ '^https://' and char_length(endpoint) <= 1000),
  p256dh text not null check (char_length(p256dh) <= 200),
  auth text not null check (char_length(auth) <= 100),
  created_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now()
);
create index if not exists push_subs_user on public.push_subs (user_id);
-- Customers you block for abuse: they can't order, write, or report. (A shop that misbehaves is suspended instead.)
create table if not exists public.blocked_users (
  user_id uuid primary key references auth.users(id) on delete cascade,
  reason text not null check (char_length(reason) between 5 and 300),
  created_by uuid,
  created_at timestamptz not null default now()
);
-- Your private copy of a shop that was deleted (by you, or with its account): the shop, its products, every order with
-- its items, payments, chat and problem, its reports and plan payments. Only you can open it, and each look is logged.
create table if not exists public.archives (
  id bigint generated always as identity primary key,
  shop_id uuid not null,
  shop_name text not null,
  slug text not null,
  owner_email text,
  reason text not null default '',
  deleted_by uuid,
  data jsonb not null,
  purged boolean not null default false,
  created_at timestamptz not null default now()
);
-- Email backup: when you last had ShopDesk open, whether you want the emails, and the secret in each email's
-- "Stop these emails" link. Only the database's own functions read it.
create table if not exists public.email_settings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  emails_on boolean not null default true,
  token uuid not null unique default gen_random_uuid(),
  seen_at timestamptz,
  sent_at timestamptz,
  sent_day date,
  sent_today int not null default 0,
  updated_at timestamptz not null default now()
);
create table if not exists public.push_keys (
  id integer primary key default 1 check (id = 1),
  public_key text not null,
  private_jwk jsonb not null,
  created_at timestamptz not null default now()
);

-- ---------- upgrades for databases made with an earlier version of this file ----------
-- Vetting: new shops wait for your approval before their order page opens.
alter table public.shops add column if not exists sells text not null default '' check (char_length(sells) <= 120);
alter table public.shops add column if not exists location text not null default '' check (char_length(location) <= 80);
alter table public.shops add column if not exists social text not null default '' check (char_length(social) <= 80);
alter table public.shops add column if not exists reviewed_at timestamptz;
alter table public.shops add column if not exists review_note text not null default '' check (char_length(review_note) <= 300);
alter table public.shops add column if not exists details_changed_at timestamptz;
alter table public.shops drop constraint if exists shops_status_check;
alter table public.shops add constraint shops_status_check check (status in ('pending', 'active', 'suspended', 'banned', 'rejected'));
alter table public.shops alter column status set default 'pending';
-- Link names ShopDesk uses for its own pages can't be taken by a shop.
alter table public.shops drop constraint if exists shops_slug_reserved;
alter table public.shops add constraint shops_slug_reserved check (slug not in ('admin', 'privacy', 'orders', 'order', 'login', 'signin', 'shopdesk', 'help', 'support', 'api', 'app', 'email-off', 'account', 'shops', 'carts', 'legal', 'terms', 'prohibited', 'pay'));
-- Plans: a shop is open until paid_until (plus the grace days in settings).
alter table public.shops add column if not exists paid_until timestamptz;
-- Free plan: a shop whose plan has run out can still take this many orders a month (0 = no free plan, every shop pays).
alter table public.settings add column if not exists free_orders integer not null default 30 check (free_orders between 0 and 10000);
update public.shops set paid_until = coalesce(reviewed_at, created_at) + make_interval(days => (select trial_days from public.settings where id = 1))
  where status = 'active' and paid_until is null;
-- Nudges: alerts (phone and email) that bring a shop back when orders are waiting, it has no products yet, or it has gone quiet.
-- One row per nudge sent, so each kind goes out at most so often.
create table if not exists public.shop_nudges (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  kind text not null check (kind in ('orders_waiting', 'no_products', 'quiet', 'weekly', 'slow')),
  sent_at timestamptz not null default now()
);
create index if not exists shop_nudges_shop on public.shop_nudges (shop_id, kind, sent_at desc);
alter table public.shop_nudges enable row level security;
revoke all on public.shop_nudges from anon, authenticated;
-- Products you hide stay hidden: vendors can't show them again.
alter table public.products add column if not exists hidden_by_admin boolean not null default false;
alter table public.products add column if not exists hidden_reason text not null default '' check (char_length(hidden_reason) <= 200);
-- When a customer tapped "I've sent the money".
alter table public.orders add column if not exists customer_says_paid_at timestamptz;
-- Order tracking: who ordered (if signed in), when the shop confirmed, the rider and the promised delivery time, and who confirmed receipt.
alter table public.orders add column if not exists customer_id uuid references auth.users(id) on delete set null;
alter table public.orders add column if not exists confirmed_at timestamptz;
alter table public.orders add column if not exists out_at timestamptz;
alter table public.orders add column if not exists rider_name text not null default '' check (char_length(rider_name) <= 60);
alter table public.orders add column if not exists rider_phone text not null default '' check (char_length(rider_phone) <= 20);
alter table public.orders add column if not exists deliver_by timestamptz;
alter table public.orders add column if not exists received_at timestamptz;
alter table public.orders add column if not exists received_by text check (received_by in ('customer', 'shop'));
create index if not exists orders_customer on public.orders (customer_id, created_at desc);
-- Order codes: the shop's initials plus the order number (Bimpe's Beauty -> BB-1043), for customers' transfer notes.
-- Set once when the shop is made and never changed, so codes in old transfers still match.
alter table public.shops add column if not exists order_prefix text not null default '' check (order_prefix ~ '^[A-Z]{0,3}$');
create or replace function public.order_prefix_for(p_name text) returns text
language sql immutable set search_path = public as $$
  select coalesce(nullif(case when coalesce(array_length(w, 1), 0) >= 2 then upper(left(w[1], 1) || left(w[2], 1)) else upper(left(coalesce(w[1], ''), 2)) end, ''), 'SD')
  from (select array_remove(regexp_split_to_array(regexp_replace(coalesce(p_name, ''), '[^A-Za-z ]', '', 'g'), '\s+'), '') w) x;
$$;
update public.shops set order_prefix = public.order_prefix_for(name) where order_prefix = '';
-- Packing checklist: every item is ticked as packed before the order goes to a rider or is collected. An optional packing photo.
alter table public.order_items add column if not exists packed boolean not null default false;
alter table public.orders add column if not exists packing_photo text check (char_length(packing_photo) <= 200);
-- Reports can name the order they're about, and who sent them (when signed in).
alter table public.reports add column if not exists order_id bigint references public.orders(id) on delete set null;
alter table public.reports add column if not exists reporter_id uuid references auth.users(id) on delete set null;
-- Refunds you order: when you decide a customer was right, the shop has 48 hours to refund or its page stops taking orders.
alter table public.problems add column if not exists owed_amount integer check (owed_amount > 0);
alter table public.problems add column if not exists owed_by timestamptz;
alter table public.problems add column if not exists owed_sent_at timestamptz;
alter table public.problems add column if not exists owed_paid_at timestamptz;
alter table public.problems add column if not exists owed_cleared_by text check (owed_cleared_by in ('customer', 'admin', 'auto', 'shopdesk'));
alter table public.problems add column if not exists refund_auto boolean not null default false; -- ShopDesk sent the refund back itself
-- The shop's proof that it sent the refund (a photo of the transfer), and when the customer said it didn't arrive.
alter table public.problems add column if not exists owed_receipt text check (char_length(owed_receipt) <= 200);
alter table public.problems add column if not exists owed_disputed_at timestamptz;
-- Send it back: for a damaged or wrong item the shop can ask for it back before refunding. The shop pays the pickup.
alter table public.problems drop constraint if exists problems_reply_check;
alter table public.problems add constraint problems_reply_check check (reply in ('refund', 'resend', 'explain', 'return'));
alter table public.problems drop constraint if exists problems_escalated_by_check;
alter table public.problems add constraint problems_escalated_by_check check (escalated_by in ('customer', 'no_reply', 'shop'));
alter table public.problems add column if not exists return_got_at timestamptz;
-- The shop rules a shop has accepted (2: no damaged, fake or used items sold as new). New shops accept them at sign-up.
alter table public.shops add column if not exists rules_v int not null default 0;
alter table public.shops alter column rules_v set default 2;
-- Flags: one for every complaint ShopDesk decides against a shop, and for a return it didn't collect in 3 days.
-- 3 in 90 days close the shop's page until you review it.
create table if not exists public.shop_flags (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  problem_id bigint references public.problems(id) on delete set null,
  reason text not null check (char_length(reason) between 3 and 200),
  created_at timestamptz not null default now()
);
create index if not exists shop_flags_shop on public.shop_flags (shop_id, created_at desc);
alter table public.shop_flags enable row level security;
-- Reports can be about one chat message, and about the customer (a shop reporting a rude customer) as well as the shop.
alter table public.reports add column if not exists message_id bigint references public.messages(id) on delete set null;
alter table public.reports add column if not exists about text not null default 'shop' check (about in ('shop', 'customer'));
-- Why an order was cancelled (the customer sees it): not paid in 48 hours, by the customer, or the shop's reason.
alter table public.orders add column if not exists cancel_reason text check (cancel_reason in ('unpaid', 'customer', 'out_of_stock', 'cant_deliver', 'customer_asked', 'other', 'not_sent'));
alter table public.orders add column if not exists cancel_note text not null default '' check (char_length(cancel_note) <= 200);
-- Payment reminders ShopDesk sent the customer (see remind_buyers): how many, and when the last one went.
alter table public.orders add column if not exists reminders smallint not null default 0 check (reminders between 0 and 2);
alter table public.orders add column if not exists reminded_at timestamptz;
-- A shop message with an account number that isn't the shop's: a payment-scam warning sign, shown to you.
alter table public.messages add column if not exists flag text check (flag in ('other_account'));
-- What the customer saw: each order line keeps the product photo from the moment of the order (older orders get today's).
alter table public.order_items add column if not exists photo_path text check (char_length(photo_path) <= 200);
update public.order_items i set photo_path = p.photo_path from public.products p where i.product_id = p.id and i.photo_path is null;
-- Sale prices: what the customer pays instead of the price, until the shop takes it off.
alter table public.products add column if not exists sale_price integer;
alter table public.products drop constraint if exists products_sale_price_check;
alter table public.products add constraint products_sale_price_check check (sale_price is null or (sale_price > 0 and sale_price < price));
-- Choices: a product can come in sizes (or colours, packs...), one list per product, each with its own price, sale price and
-- stock. What the list is called ("Size") is the product's option_label. A product with choices takes its price (the lowest)
-- and its stock (all of them added up) from them; see product_options_sync.
alter table public.products add column if not exists option_label text not null default '' check (char_length(option_label) <= 20);
-- What the shop says about a product (optional). Customers read it in the product's details.
alter table public.products add column if not exists description text not null default '' check (char_length(description) <= 300);
create table if not exists public.product_options (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  shop_id uuid not null references public.shops(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 30),
  price integer not null check (price > 0 and price <= 100000000),
  sale_price integer check (sale_price is null or (sale_price > 0 and sale_price < price)),
  stock integer not null default 0 check (stock >= 0),
  sort_order smallint not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists product_options_product on public.product_options (product_id, sort_order);
-- Each order line keeps the choice it was for (the line's name says it too: "Sweet Obsession · 50ml").
alter table public.order_items add column if not exists option_id uuid references public.product_options(id) on delete set null;
alter table public.order_items add column if not exists option_name text not null default '' check (char_length(option_name) <= 30);
-- The customer's map pin, when they tap "Use my current location". It goes with the address after 180 days.
alter table public.orders add column if not exists delivery_lat double precision check (delivery_lat between -90 and 90);
alter table public.orders add column if not exists delivery_lng double precision check (delivery_lng between -180 and 180);
-- The sales report (update 013): the customer's area, where they came from (Instagram, TikTok, a WhatsApp link...),
-- the price before a sale on each line, and the shop's monthly goal.
alter table public.orders add column if not exists area text not null default '' check (char_length(area) <= 40);
alter table public.orders add column if not exists source text not null default 'direct'
  check (source in ('whatsapp', 'instagram', 'tiktok', 'facebook', 'snapchat', 'x', 'direct'));
alter table public.order_items add column if not exists was_price integer check (was_price > 0);
alter table public.customers add column if not exists area text not null default '' check (char_length(area) <= 40);
-- addresses: keep the 10 used most recently; the address saved before addresses became a list is the first one
create or replace function public.customer_addresses_keep() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from public.customer_addresses where user_id = new.user_id
    and id not in (select id from public.customer_addresses where user_id = new.user_id order by used_at desc, created_at desc limit 10);
  return null;
end $$;
drop trigger if exists customer_addresses_keep on public.customer_addresses;
create trigger customer_addresses_keep after insert on public.customer_addresses for each row execute function public.customer_addresses_keep();
insert into public.customer_addresses (user_id, address, area, used_at)
select user_id, trim(address), area, updated_at from public.customers where char_length(trim(address)) >= 3 and trim(address) not like 'Map pin %'
on conflict do nothing;
alter table public.shops add column if not exists monthly_goal integer not null default 0 check (monthly_goal between 0 and 2000000000);
-- Money out: what a shop spends to run (restock, packaging, transport...), so Sales shows what's left.
create table if not exists public.money_out (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  amount integer not null check (amount > 0 and amount <= 1000000000),
  kind text not null default 'other' check (kind in ('restock', 'packaging', 'transport', 'data', 'rent', 'staff', 'ads', 'shopdesk', 'other')),
  note text not null default '' check (char_length(note) <= 80),
  spent_on date not null default ((now() at time zone 'Africa/Lagos')::date) check (spent_on >= date '2020-01-01'),
  created_at timestamptz not null default now()
);
create index if not exists money_out_shop on public.money_out (shop_id, spent_on);

-- ---------- helpers ----------
-- owner-lock.sql later pins is_admin() to your one owner account. If you run this file again, run owner-lock.sql again too.
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where user_id = auth.uid());
$$;

create or replace function public.my_shop_id() returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.shops where owner_id = auth.uid();
$$;

-- A shop owner can also buy from other shops with the same email (never from their own shop).
-- A customer account can't open a shop: customers only buy for now, so a shop needs an email that has never shopped.
create or replace function public.has_shop(p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.shops where owner_id = p_user);
$$;

create or replace function public.has_shopped(p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.orders where customer_id = p_user) or exists (select 1 from public.customers where user_id = p_user);
$$;

-- What the signed-in account is, so the app can explain before anyone fills in a form.
create or replace function public.my_account() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('vendor', public.has_shop(auth.uid()), 'customer', public.has_shopped(auth.uid()),
    'shop_slug', (select slug from public.shops where owner_id = auth.uid()));
$$;

-- A shop takes orders once you've approved it. ShopDesk is free for shops: there's no plan to run out.
create or replace function public.shop_open(s public.shops) returns boolean
language sql stable security definer set search_path = public as $$
  select s.status = 'active';
$$;

-- An order's code, as customers and the shop see it (BB-1043).
create or replace function public.order_code(p_prefix text, p_id bigint) returns text
language sql immutable set search_path = public as $$
  select coalesce(nullif(p_prefix, ''), 'SD') || '-' || p_id;
$$;

-- A problem the shop hasn't answered within 48 hours goes to you, even before anyone opens it.
create or replace function public.problem_status(p public.problems) returns text
language sql stable set search_path = public as $$
  select case when p.status = 'open' and p.created_at < now() - interval '48 hours' then 'with_shopdesk' else p.status end;
$$;

-- ShopDesk decides within 48 hours of a problem coming to it (the customer asking, or the shop not answering in 48 hours).
create or replace function public.problem_decide_by(p public.problems) returns timestamptz
language sql immutable as $$
  select coalesce(p.escalated_at, p.created_at + interval '48 hours') + interval '48 hours';
$$;
revoke execute on function public.problem_decide_by(public.problems) from public, anon, authenticated;

-- Can the customer still report a problem? Up to 3 days after delivery, or once the promised delivery time has passed.
create or replace function public.can_report(o public.orders) returns boolean
language sql stable security definer set search_path = public as $$
  select ((o.status = 'delivered' and o.done_at > now() - interval '3 days') or (o.status = 'out' and o.deliver_by < now()))
    and not exists (select 1 from public.problems p where p.order_id = o.id);
$$;

-- Money and times the way people read them: ₦12,500 and Sat 8 Nov, 3pm (Lagos time).
create or replace function public.naira(p int) returns text
language sql immutable set search_path = public as $$
  select '₦' || to_char(coalesce(p, 0), 'FM999,999,999,990');
$$;
create or replace function public.lagos_time(p timestamptz) returns text
language sql stable set search_path = public as $$
  select replace(to_char(p at time zone 'Africa/Lagos', 'Dy FMDD Mon, FMHH12:MIam'), ':00', '');
$$;
create or replace function public.kind_text(p text) returns text
language sql immutable set search_path = public as $$
  select case p when 'not_arrived' then 'Didn''t arrive' when 'wrong_item' then 'Wrong item' when 'damaged' then 'Damaged'
    when 'missing_item' then 'Something missing' else 'Something else' end;
$$;

-- A shop that owes a refund past its deadline takes no new orders until it sends it with a receipt and the customer
-- doesn't say otherwise (or you clear it). A customer can't keep a shop paused by staying silent: see tidy().
create or replace function public.shop_owes(p_shop uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.problems where shop_id = p_shop and owed_amount is not null and owed_paid_at is null and owed_by < now()
    and (owed_sent_at is null or owed_disputed_at is not null));
$$;

-- Chat stays open while the order is moving, for 7 days after it's done, and while a problem or a refund is open.
create or replace function public.can_chat(o public.orders) returns boolean
language sql stable security definer set search_path = public as $$
  select o.customer_id is not null and (o.status in ('awaiting', 'part', 'paid', 'out') or coalesce(o.done_at, o.created_at) > now() - interval '7 days'
    or exists (select 1 from public.problems p where p.order_id = o.id and (p.closed_at is null or (p.owed_amount is not null and p.owed_paid_at is null))));
$$;

-- Fair use. Blocked customers can't order, write or report.
create or replace function public.is_blocked(p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.blocked_users where user_id = p_user);
$$;
-- Why a customer can't report a problem right now (null if they can): too many open, too many this month,
-- or too many decided against them lately.
create or replace function public.report_block(p_user uuid) returns text
language sql stable security definer set search_path = public as $$
  select case
    when public.is_blocked(p_user) then 'Your account is blocked. Contact ShopDesk.'
    when (select count(*) from public.problems where customer_id = p_user and decision = 'shop' and decided_at > now() - interval '90 days') >= 2
      and (select max(decided_at) from public.problems where customer_id = p_user and decision = 'shop') > now() - interval '30 days'
      then 'Reporting is paused on your account for now. Contact ShopDesk.'
    when (select count(*) from public.problems where customer_id = p_user and status not in ('sorted', 'decided')) >= 2
      then 'You have 2 open problems. Wait for them to be sorted.'
    when (select count(*) from public.problems where customer_id = p_user and created_at > now() - interval '30 days') >= 3
      then 'You''ve reported 3 orders this month. Contact ShopDesk.'
  end;
$$;
-- The reason the customer sees for a cancelled order.
create or replace function public.cancel_text(p text) returns text
language sql immutable set search_path = public as $$
  select case p when 'unpaid' then 'not paid in 48 hours' when 'customer' then 'you cancelled it' when 'out_of_stock' then 'out of stock'
    when 'cant_deliver' then 'can''t deliver there' when 'customer_asked' then 'you asked to cancel'
    when 'not_sent' then 'the shop didn''t send it in time' else 'cancelled by the shop' end;
$$;

-- Alerts. Nobody gets an alert about their own action.
create or replace function public.notify(p_user uuid, p_order bigint, p_kind text, p_title text, p_body text, p_url text) returns void
language plpgsql security definer set search_path = public as $$
begin
  -- you don't hear about your own actions; the automatic clean-up (tidy) tells everyone
  if p_user is null or (p_user = auth.uid() and coalesce(current_setting('shopdesk.system', true), '') <> 'on') then return; end if;
  insert into public.notifications (user_id, order_id, kind, title, body, url)
  values (p_user, p_order, p_kind, left(coalesce(p_title, ''), 120), left(coalesce(p_body, ''), 300), left(coalesce(p_url, '/'), 200));
end $$;
create or replace function public.notify_admins(p_kind text, p_title text, p_body text, p_url text) returns void
language sql security definer set search_path = public as $$
  select public.notify(user_id, null, p_kind, p_title, p_body, p_url) from public.admins;
$$;

-- ---------- row-level security ----------
alter table public.shops enable row level security;
alter table public.products enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.payments enable row level security;
alter table public.reports enable row level security;
alter table public.admins enable row level security;
alter table public.audit_log enable row level security;
alter table public.settings enable row level security;
alter table public.plan_payments enable row level security;
alter table public.announcements enable row level security;
alter table public.customers enable row level security;
alter table public.problems enable row level security;
alter table public.messages enable row level security;
alter table public.notifications enable row level security;
alter table public.push_subs enable row level security;
alter table public.push_keys enable row level security;
alter table public.blocked_users enable row level security;
alter table public.archives enable row level security;
alter table public.email_settings enable row level security;
alter table public.money_out enable row level security;
alter table public.product_options enable row level security;

drop policy if exists shops_owner_read on public.shops;
create policy shops_owner_read on public.shops for select to authenticated using (owner_id = auth.uid());
drop policy if exists shops_owner_insert on public.shops;
create policy shops_owner_insert on public.shops for insert to authenticated with check (owner_id = auth.uid() and status = 'pending');
drop policy if exists shops_owner_update on public.shops;
create policy shops_owner_update on public.shops for update to authenticated using (owner_id = auth.uid()) with check (owner_id = auth.uid());

drop policy if exists products_owner_all on public.products;
create policy products_owner_all on public.products for all to authenticated using (shop_id = public.my_shop_id()) with check (shop_id = public.my_shop_id());
-- A shop reads its products' choices. They're only changed through save_product, add_option_stock and orders.
drop policy if exists product_options_owner_read on public.product_options;
create policy product_options_owner_read on public.product_options for select to authenticated using (shop_id = public.my_shop_id());

drop policy if exists orders_owner_read on public.orders;
create policy orders_owner_read on public.orders for select to authenticated using (shop_id = public.my_shop_id());
drop policy if exists items_owner_read on public.order_items;
create policy items_owner_read on public.order_items for select to authenticated
  using (exists (select 1 from public.orders o where o.id = order_id and o.shop_id = public.my_shop_id()));
drop policy if exists money_out_owner on public.money_out;
create policy money_out_owner on public.money_out for all to authenticated using (shop_id = public.my_shop_id()) with check (shop_id = public.my_shop_id());
drop policy if exists payments_owner_read on public.payments;
create policy payments_owner_read on public.payments for select to authenticated using (shop_id = public.my_shop_id());
drop policy if exists customers_own on public.customers;
create policy customers_own on public.customers for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
alter table public.customer_addresses enable row level security;
drop policy if exists addresses_own on public.customer_addresses;
create policy addresses_own on public.customer_addresses for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
-- A shop reads the problems reported on its own orders. Nobody writes to problems directly; the functions below do.
drop policy if exists problems_owner_read on public.problems;
create policy problems_owner_read on public.problems for select to authenticated using (shop_id = public.my_shop_id());
-- A chat is read by the shop and by the customer who placed the order. Messages are only added through send_message.
drop policy if exists messages_parties_read on public.messages;
create policy messages_parties_read on public.messages for select to authenticated using (shop_id = public.my_shop_id() or customer_id = auth.uid());
-- Everyone reads only their own alerts.
drop policy if exists notifications_own_read on public.notifications;
create policy notifications_own_read on public.notifications for select to authenticated using (user_id = auth.uid());
-- reports, admins, audit_log, push_subs, push_keys, blocked_users, archives and email_settings have no policies: nobody reads them directly; functions do.

-- Table rights: customers (anon) get nothing directly. Vendors can't change a shop's status or move money fields by hand.
revoke all on public.shops, public.products, public.orders, public.order_items, public.payments, public.reports, public.admins, public.audit_log, public.settings, public.plan_payments, public.announcements, public.customers, public.problems,
  public.messages, public.notifications, public.push_subs, public.push_keys, public.blocked_users, public.archives, public.email_settings, public.product_options,
  public.money_out from anon, authenticated;
grant select on public.shops to authenticated;
-- Vendors fill in these columns only; status, review fields and dates are set by the database and by you.
grant insert (owner_id, name, slug, bank, account_number, account_name, whatsapp, delivery_paid_by, sells, location, social) on public.shops to authenticated;
grant update (name, slug, bank, account_number, account_name, whatsapp, delivery_paid_by, sells, location, social, last_active_at, monthly_goal) on public.shops to authenticated;
-- Vendors hide a product instead of deleting it, so orders and your records keep it.
-- Changes to a product (name, photo, prices, choices, stock) go through save_product, which checks them; only hiding is direct.
grant select on public.products, public.product_options to authenticated;
grant insert (shop_id, name, price, stock, low_at, photo_path, active) on public.products to authenticated;
grant update (active) on public.products to authenticated;
grant select on public.orders, public.order_items, public.payments, public.problems, public.messages, public.notifications to authenticated;
-- A customer reads, saves and deletes only their own saved details (the policy above).
grant select, delete on public.customers to authenticated;
grant insert (user_id, name, phone, address, area) on public.customers to authenticated;
grant update (name, phone, address, area, updated_at) on public.customers to authenticated;
revoke all on public.customer_addresses from anon, authenticated;
grant select, delete on public.customer_addresses to authenticated;
grant insert (user_id, address, area) on public.customer_addresses to authenticated;
grant update (address, area, used_at) on public.customer_addresses to authenticated;
-- A shop keeps its own money out: adds, reads and removes (the policy above keeps it to its own rows).
grant select, delete on public.money_out to authenticated;
grant insert (shop_id, amount, kind, note, spent_on) on public.money_out to authenticated;

-- ---------- vetted shops: watch what changes after approval ----------
-- Once a shop has been approved, a change of name, link or payment account goes in your audit log,
-- and a changed payment account is flagged on your dashboard for two weeks (the usual way a scam starts).
create or replace function public.shops_watch_changes() returns trigger
language plpgsql security definer set search_path = public as $$
declare d text := '';
begin
  if old.status = 'pending' then return new; end if;
  if new.name is distinct from old.name then d := d || 'name: ' || old.name || ' -> ' || new.name || '; '; end if;
  if new.slug is distinct from old.slug then d := d || 'link: ' || old.slug || ' -> ' || new.slug || '; '; end if;
  if new.bank is distinct from old.bank or new.account_number is distinct from old.account_number or new.account_name is distinct from old.account_name then
    d := d || 'payment account: ' || old.bank || ' ' || old.account_number || ' (' || old.account_name || ') -> ' || new.bank || ' ' || new.account_number || ' (' || new.account_name || '); ';
    new.details_changed_at := now();
  end if;
  if d <> '' then insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'shop_changed', new.id, left(d, 300)); end if;
  return new;
end $$;
drop trigger if exists shops_watch_changes on public.shops;
create trigger shops_watch_changes before update on public.shops for each row execute function public.shops_watch_changes();

-- ---------- customers can't open a shop ----------
create or replace function public.shops_one_role() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if public.has_shopped(new.owner_id) then
    raise exception 'This email is a customer account. Use another email for your shop.';
  end if;
  return new;
end $$;
drop trigger if exists shops_one_role on public.shops;
create trigger shops_one_role before insert on public.shops for each row execute function public.shops_one_role();

-- A new shop gets its order-code initials from its name.
create or replace function public.shops_set_prefix() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.order_prefix := public.order_prefix_for(new.name);
  return new;
end $$;
drop trigger if exists shops_set_prefix on public.shops;
create trigger shops_set_prefix before insert on public.shops for each row execute function public.shops_set_prefix();


-- ---------- alerts: what the other side hears when an order moves ----------
-- The customer hears when the shop confirms, gets the money, sends it or marks it delivered;
-- the shop hears when the customer says they've paid or got it. (New orders, messages and problems alert from their own functions.)
create or replace function public.orders_notify() returns trigger
language plpgsql security definer set search_path = public as $$
declare s public.shops; c text; cu text; su text; due int;
begin
  select * into s from public.shops where id = new.shop_id;
  c := public.order_code(s.order_prefix, new.id);
  cu := '/o/' || new.public_token;
  su := '/?order=' || new.id || '#orders';
  due := new.items_total + case when new.delivery_paid_by = 'customer' then coalesce(new.delivery_fee, 0) else 0 end - new.amount_paid;
  if new.status = 'cancelled' and old.status <> 'cancelled' then
    perform public.notify(new.customer_id, new.id, 'cancelled', s.name, c || ' was cancelled: ' || public.cancel_text(new.cancel_reason) || '.', cu);
    if new.cancel_reason = 'customer' then
      perform public.notify(s.owner_id, new.id, 'cancelled', new.customer_name || ' cancelled ' || c, 'The items are back in stock.', su);
    elsif new.cancel_reason = 'unpaid' then
      perform public.notify(s.owner_id, new.id, 'cancelled', c || ' cancelled', 'Not paid in 48 hours. The items are back in stock.', su);
    end if;
  elsif new.status = 'paid' and old.status in ('awaiting', 'part') then
    perform public.notify(new.customer_id, new.id, 'paid', s.name, c || ': payment received. Packing now.', cu);
  elsif new.status = 'part' and new.amount_paid > old.amount_paid then
    perform public.notify(new.customer_id, new.id, 'part_paid', s.name, c || ': ' || public.naira(new.amount_paid - old.amount_paid) || ' received. ' || public.naira(due) || ' left.', cu);
  elsif new.status in ('awaiting', 'part') and old.confirmed_at is null and new.confirmed_at is not null then
    perform public.notify(new.customer_id, new.id, 'confirmed', s.name, c || ' confirmed. Pay ' || public.naira(due) || '.', cu);
  elsif new.status in ('awaiting', 'part') and new.delivery_fee is distinct from old.delivery_fee then
    perform public.notify(new.customer_id, new.id, 'fee', s.name, c || ': delivery is now ' || public.naira(new.delivery_fee) || '. Pay ' || public.naira(due) || '.', cu);
  elsif new.status = 'out' and old.status <> 'out' then
    if new.mode = 'pickup' then
      perform public.notify(new.customer_id, new.id, 'ready', s.name, c || ' is ready. Collect from ' || public.lagos_time(new.deliver_by) || '.', cu);
    elsif new.delivery_by = 'shopdesk' then
      perform public.notify(new.customer_id, new.id, 'out', s.name, c || ' is booked with ' || new.rider_name || '. We''ll tell you when it''s picked up.', cu);
    else
      perform public.notify(new.customer_id, new.id, 'out', s.name, c || ' is on its way with ' || new.rider_name || ', ' || new.rider_phone || '. By ' || public.lagos_time(new.deliver_by) || '.', cu);
    end if;
  elsif new.status = 'out' and new.deliver_by is distinct from old.deliver_by then
    perform public.notify(new.customer_id, new.id, 'moved', s.name, c || ': new time ' || public.lagos_time(new.deliver_by) || '.', cu);
  elsif new.status = 'delivered' and old.status <> 'delivered' and new.received_by = 'shop' then
    perform public.notify(new.customer_id, new.id, 'delivered', s.name, c || ' delivered. Got everything?', cu);
  elsif new.received_by = 'customer' and old.received_by is distinct from 'customer' then
    perform public.notify(s.owner_id, new.id, 'received', new.customer_name || ' got ' || c, 'Confirmed ' || public.lagos_time(now()) || '.', su);
  elsif new.customer_says_paid and not old.customer_says_paid then
    perform public.notify(s.owner_id, new.id, 'says_paid', new.customer_name || ' says they paid', c || ' · ' || public.naira(due) || '. Check your bank app.', su);
  end if;
  return null;
end $$;
drop trigger if exists orders_notify on public.orders;
create trigger orders_notify after update on public.orders for each row execute function public.orders_notify();

-- You hear about a new shop once its owner has sent a photo of their ID (submit_verification), not when the form is filled,
-- so this no longer runs on a new shop (kept so older updates still find it).
create or replace function public.shops_notify_admins() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.notify_admins('new_shop', 'New shop waiting', new.name, '/admin#applications');
  return null;
end $$;
drop trigger if exists shops_notify_admins on public.shops;

-- ---------- ratings and Shops near you ----------
-- One rating per customer per shop (1 to 5 stars and a comment), only after a delivered order; everyone can read them.
create table if not exists public.shop_ratings (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  customer_id uuid not null references auth.users(id) on delete cascade,
  order_id bigint references public.orders(id) on delete set null,
  stars smallint not null check (stars between 1 and 5),
  comment text not null default '' check (char_length(comment) <= 400),
  hidden_by_admin boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (shop_id, customer_id)
);
create index if not exists shop_ratings_shop on public.shop_ratings (shop_id, updated_at desc);
-- read and written only through the functions below
alter table public.shop_ratings enable row level security;
revoke all on public.shop_ratings from anon, authenticated;

-- "Funmi Adebayo" -> "Funmi A."
create or replace function public.short_name(p text) returns text
language sql immutable set search_path = public as $$
  select case when coalesce(trim(p), '') = '' then 'A customer'
    else (regexp_split_to_array(trim(p), '\s+'))[1] ||
      coalesce(' ' || upper(left((regexp_split_to_array(trim(p), '\s+'))[2], 1)) || '.', '') end;
$$;

-- A shop's average and number of ratings (ratings ShopDesk hid don't count).
create or replace function public.shop_rating(p_shop uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('rating', round(avg(stars)::numeric, 1), 'ratings', count(*))
  from public.shop_ratings where shop_id = p_shop and not hidden_by_admin;
$$;

-- The customer rates the shop from one of their delivered orders. A second order lets them change it; it stays one rating.
create or replace function public.rate_shop(p_token uuid, p_stars int, p_comment text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare o public.orders; s public.shops; v_new boolean; v_comment text;
begin
  if auth.uid() is null then raise exception 'Sign in to rate this shop.'; end if;
  select * into o from public.orders where public_token = p_token and customer_id = auth.uid();
  if not found then raise exception 'Only the customer who placed this order can rate the shop.'; end if;
  if o.status <> 'delivered' then raise exception 'You can rate the shop once your order is delivered.'; end if;
  if p_stars is null or p_stars not between 1 and 5 then raise exception 'Pick 1 to 5 stars.'; end if;
  if public.is_blocked(auth.uid()) then raise exception 'Your account can''t rate shops. Contact ShopDesk.'; end if;
  v_comment := left(trim(coalesce(p_comment, '')), 400);
  select * into s from public.shops where id = o.shop_id;
  v_new := not exists (select 1 from public.shop_ratings where shop_id = o.shop_id and customer_id = auth.uid());
  insert into public.shop_ratings (shop_id, customer_id, order_id, stars, comment)
  values (o.shop_id, auth.uid(), o.id, p_stars, v_comment)
  on conflict (shop_id, customer_id) do update
    set stars = excluded.stars, comment = excluded.comment, order_id = excluded.order_id, updated_at = now();
  perform public.notify(s.owner_id, o.id, 'rating',
    case when v_new then 'New rating: ' else 'Rating changed: ' end || p_stars || ' star' || case when p_stars = 1 then '' else 's' end,
    public.short_name(o.customer_name) || case when v_comment <> '' then ': ' || v_comment else ' rated your shop.' end,
    '/' || s.slug || '/ratings');
  return public.shop_rating(o.shop_id) || jsonb_build_object('stars', p_stars, 'comment', v_comment);
end $$;

-- What this customer gave the shop of this order, or null if they haven't rated it.
create or replace function public.my_shop_rating(p_token uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('stars', r.stars, 'comment', r.comment, 'at', r.updated_at)
  from public.orders o join public.shop_ratings r on r.shop_id = o.shop_id and r.customer_id = o.customer_id
  where o.public_token = p_token and o.customer_id = auth.uid();
$$;

-- A shop's ratings page: the average, how many of each star, and the newest 50 comments.
create or replace function public.shop_reviews(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('name', s.name, 'slug', s.slug) || public.shop_rating(s.id) || jsonb_build_object(
    'stars', (select jsonb_object_agg(k, (select count(*) from public.shop_ratings r where r.shop_id = s.id and not r.hidden_by_admin and r.stars = k))
      from generate_series(1, 5) k),
    'reviews', coalesce((select jsonb_agg(jsonb_build_object('who', x.who, 'stars', x.stars, 'comment', x.comment, 'at', x.updated_at, 'bought', x.bought)
        order by x.updated_at desc)
      from (select public.short_name(coalesce(nullif(c.name, ''), o.customer_name)) who, r.stars, r.comment, r.updated_at,
              (select string_agg(i.name, ', ' order by i.id) from public.order_items i where i.order_id = r.order_id) bought
            from public.shop_ratings r
            left join public.customers c on c.user_id = r.customer_id
            left join public.orders o on o.id = r.order_id
            where r.shop_id = s.id and not r.hidden_by_admin
            order by r.updated_at desc limit 50) x), '[]'::jsonb))
  from public.shops s where s.slug = lower(p_slug) and s.status = 'active';
$$;

-- A test shop (marked in Admin) can be paid online even while Pay online is off for everyone, and stays out of Shops near you.
alter table public.shops add column if not exists pay_test boolean not null default false;

-- Shops near you: every shop taking orders that has something to sell (test shops left out). The app sorts them by the customer's area.
create or replace function public.shops_near() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('name', s.name, 'slug', s.slug, 'sells', s.sells, 'location', s.location,
      'photo_path', (select p.photo_path from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin
        order by p.created_at desc limit 1)) || public.shop_rating(s.id) order by s.created_at), '[]'::jsonb)
  from public.shops s
  where public.shop_open(s) and not public.shop_owes(s.id) and not s.pay_test
    and exists (select 1 from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin);
$$;

-- ---------- customers: the order page ----------
-- ---------- note for the shop, discount codes, sale banner, receipt emails, pay links ----------
-- A note the customer leaves for the shop at checkout ("Leave it with the gateman").
alter table public.orders add column if not exists note text not null default '' check (char_length(note) <= 200);
-- A one-line sale banner at the top of the shop's page ("Sale ends 1 Dec"), shown until banner_until (Lagos date) if set.
alter table public.shops add column if not exists banner text not null default '' check (char_length(banner) <= 80);
alter table public.shops add column if not exists banner_until date;
-- verification: ID photo and selfie checked by you; the shop page shows a tick (the photos are deleted once you decide)
alter table public.shops add column if not exists verify_status text not null default 'none';
alter table public.shops drop constraint if exists shops_verify_status_check;
alter table public.shops add constraint shops_verify_status_check check (verify_status in ('none', 'pending', 'verified', 'rejected'));
alter table public.shops add column if not exists verify_note text not null default '';
alter table public.shops add column if not exists verified_at timestamptz;
alter table public.shops add column if not exists verify_sent_at timestamptz;
alter table public.shops add column if not exists id_photo text;
-- the owner's full name as typed from their ID; it must be the same names as the bank account's
alter table public.shops add column if not exists id_name text;
alter table public.shops add column if not exists selfie_photo text;
grant update (banner, banner_until) on public.shops to authenticated;

-- A shop's discount codes. Customers type the code at checkout; place_order checks it on the real prices.
-- Shops read their own; every change goes through save_coupon and delete_coupon.
create table if not exists public.coupons (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  code text not null check (code ~ '^[A-Z0-9]{3,20}$'),
  kind text not null check (kind in ('percent', 'amount')),
  value integer not null check (value > 0 and (kind <> 'percent' or value <= 90) and value <= 10000000),
  min_total integer not null default 0 check (min_total between 0 and 100000000),
  ends_on date,
  max_uses integer check (max_uses is null or max_uses between 1 and 100000),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists coupons_shop_code on public.coupons (shop_id, code);
alter table public.coupons enable row level security;
revoke all on public.coupons from anon, authenticated;
grant select on public.coupons to authenticated;
drop policy if exists coupons_owner_read on public.coupons;
create policy coupons_owner_read on public.coupons for select to authenticated
  using (exists (select 1 from public.shops s where s.id = shop_id and s.owner_id = auth.uid()));
-- the code on an order, and what it took off (items_total is already after the discount)
alter table public.orders add column if not exists coupon_id bigint references public.coupons(id) on delete set null;
alter table public.orders add column if not exists coupon_code text not null default '';
alter table public.orders add column if not exists discount integer not null default 0 check (discount >= 0);
create index if not exists orders_coupon on public.orders (coupon_id) where coupon_id is not null;

-- A second secret link to an order, only for paying it: whoever has it sees the shop, the items and what's left to pay,
-- never the customer's address or phone.
alter table public.orders add column if not exists pay_token uuid not null default gen_random_uuid();
create unique index if not exists orders_pay_token on public.orders (pay_token);

-- Receipt emails to the customer: "order placed" and "payment confirmed". Always sent (they're receipts), whatever the
-- customer chose for alert emails. The push function sends them.
create table if not exists public.receipt_emails (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.orders(id) on delete cascade,
  kind text not null check (kind in ('placed', 'paid')),
  created_at timestamptz not null default now(),
  sent_at timestamptz,
  tries integer not null default 0,
  unique (order_id, kind)
);
alter table public.receipt_emails enable row level security;
revoke all on public.receipt_emails from anon, authenticated;

-- What a code takes off an order of p_total: a percentage (rounded down) or a fixed amount, always leaving ₦100 to pay.
create or replace function public.coupon_discount(c public.coupons, p_total int) returns int
language sql immutable set search_path = public as $$
  select greatest(0, least(case when c.kind = 'percent' then p_total * c.value / 100 else c.value end, p_total - 100));
$$;

-- The shop's code, if p_user can use it now on an order of p_total. Otherwise a plain reason why not.
create or replace function public.coupon_for(p_shop uuid, p_code text, p_total int, p_user uuid) returns public.coupons
language plpgsql stable security definer set search_path = public as $$
declare c public.coupons;
begin
  select * into c from public.coupons where shop_id = p_shop and code = upper(regexp_replace(coalesce(p_code, ''), '\s', '', 'g'));
  if not found or not c.active then raise exception 'That code doesn''t work in this shop.'; end if;
  if c.ends_on is not null and c.ends_on < (now() at time zone 'Africa/Lagos')::date then raise exception 'That code has ended.'; end if;
  if c.max_uses is not null and (select count(*) from public.orders o where o.coupon_id = c.id and o.status <> 'cancelled') >= c.max_uses then
    raise exception 'That code has been used up.';
  end if;
  if p_user is not null and exists (select 1 from public.orders o where o.coupon_id = c.id and o.customer_id = p_user and o.status <> 'cancelled') then
    raise exception 'You''ve already used this code.';
  end if;
  if p_total < c.min_total then raise exception 'This code is for orders of % or more.', public.naira(c.min_total); end if;
  if public.coupon_discount(c, p_total) <= 0 then raise exception 'This order is too small for that code.'; end if;
  return c;
end $$;
revoke all on function public.coupon_discount(public.coupons, int), public.coupon_for(uuid, text, int, uuid) from public, anon, authenticated;

create or replace function public.get_storefront(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'shop', jsonb_build_object('name', s.name, 'slug', s.slug, 'bank', s.bank, 'account_number', s.account_number, 'account_name', s.account_name,
      'allow_part_payment', s.allow_part_payment, 'delivery_paid_by', s.delivery_paid_by, 'verified', s.verify_status = 'verified',
      'banner', case when s.banner <> '' and (s.banner_until is null or s.banner_until >= (now() at time zone 'Africa/Lagos')::date) then s.banner end,
      'has_coupons', exists (select 1 from public.coupons c where c.shop_id = s.id and c.active
        and (c.ends_on is null or c.ends_on >= (now() at time zone 'Africa/Lagos')::date))) || public.shop_rating(s.id),
    'products', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'price', p.price, 'sale_price', p.sale_price, 'stock', p.stock,
        'photo_path', p.photo_path, 'option_label', p.option_label, 'description', p.description,
        'options', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'price', o.price, 'sale_price', o.sale_price, 'stock', o.stock)
          order by o.sort_order, o.created_at) from public.product_options o where o.product_id = p.id), '[]'::jsonb)) order by p.created_at desc)
      from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin), '[]'::jsonb))
  from public.shops s where s.slug = lower(p_slug) and public.shop_open(s) and not public.shop_owes(s.id);
$$;

-- Places an order in one step: checks every item belongs to the shop, holds the stock, and returns a private token
-- the customer uses to see their order. Stock is locked row by row, so two customers can't take the last piece.
-- Customers must be signed in: every order belongs to an account, so it shows in their order history.
-- Each item is { product_id, qty } plus option_id for a product with choices; it costs the sale price when there is one.
-- A delivery can come with a map pin (p_customer lat and lng, from "Use my current location"); then the address may be left out.
create or replace function public.place_order(p_slug text, p_customer jsonb, p_items jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_shop public.shops; v_order public.orders; v_item jsonb; v_prod public.products; v_opt public.product_options; v_qty int; v_total int := 0;
  v_mode text; v_price int; v_full int; v_addr text; v_lat float8; v_lng float8; v_area text; v_source text;
  v_note text; v_coupon public.coupons; v_discount int := 0;
begin
  if auth.uid() is null then raise exception 'Sign in to order.'; end if;
  if public.is_blocked(auth.uid()) then raise exception 'Your account can''t place orders. Contact ShopDesk.'; end if;
  select * into v_shop from public.shops where slug = lower(p_slug);
  if not found or not public.shop_open(v_shop) or public.shop_owes(v_shop.id) then raise exception 'This shop isn''t taking orders right now.'; end if;
  -- shop owners can buy from other shops, but never from their own
  if v_shop.owner_id = auth.uid() then raise exception 'This is your own shop. You can''t order from it.'; end if;
  perform public.tidy(v_shop.id);
  -- no holding a shop's stock with orders you don't pay for
  if (select count(*) from public.orders where shop_id = v_shop.id and customer_id = auth.uid() and status = 'awaiting' and amount_paid = 0) >= 3 then
    raise exception 'You have 3 unpaid orders here. Pay or cancel one first.';
  end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 30 then raise exception 'Pick between 1 and 30 items.'; end if;
  v_mode := coalesce(p_customer->>'mode', 'delivery');
  if v_mode not in ('delivery', 'pickup') then raise exception 'Choose delivery or pick-up.'; end if;
  if char_length(trim(coalesce(p_customer->>'name', ''))) = 0 then raise exception 'Add your name.'; end if;
  if v_mode = 'delivery' and jsonb_typeof(p_customer->'lat') = 'number' and jsonb_typeof(p_customer->'lng') = 'number' then
    v_lat := round((p_customer->>'lat')::numeric, 6); v_lng := round((p_customer->>'lng')::numeric, 6);
    if v_lat not between -90 and 90 or v_lng not between -180 and 180 or (v_lat = 0 and v_lng = 0) then v_lat := null; v_lng := null; end if;
  end if;
  v_addr := case when v_mode = 'delivery' then left(trim(coalesce(p_customer->>'address', '')), 160) else '' end;
  if v_mode = 'delivery' and char_length(v_addr) < 3 then
    if v_lat is null then raise exception 'Add a delivery address.'; end if;
    v_addr := 'Map pin ' || round(v_lat::numeric, 5) || ', ' || round(v_lng::numeric, 5);
  end if;
  -- the area picked at checkout (deliveries only), and where the customer came from (for the shop's report)
  v_area := case when v_mode = 'delivery' then left(trim(coalesce(p_customer->>'area', '')), 40) else '' end;
  v_source := case when p_customer->>'source' in ('whatsapp', 'instagram', 'tiktok', 'facebook', 'snapchat', 'x') then p_customer->>'source' else 'direct' end;
  v_note := left(regexp_replace(trim(coalesce(p_customer->>'note', '')), '\s+', ' ', 'g'), 200);
  -- no more than 10 orders a minute per shop from the order page, to stop floods
  if (select count(*) from public.orders where shop_id = v_shop.id and created_at > now() - interval '1 minute') >= 10 then
    raise exception 'Too many orders at once. Try again in a minute.';
  end if;
  insert into public.orders (shop_id, customer_id, customer_name, customer_phone, mode, address, items_total, delivery_paid_by, delivery_lat, delivery_lng, area, source, note)
  values (v_shop.id, auth.uid(), left(trim(p_customer->>'name'), 60), left(trim(coalesce(p_customer->>'phone', '')), 20), v_mode,
          v_addr, 0, v_shop.delivery_paid_by, v_lat, v_lng, v_area, v_source, v_note)
  returning * into v_order;
  -- signed-in customers: remember their details for next time (an address they typed, not a map pin)
  if auth.uid() is not null then
    insert into public.customers (user_id, name, phone, address, area)
    values (auth.uid(), v_order.customer_name, v_order.customer_phone, case when v_addr like 'Map pin %' then '' else v_addr end, v_area)
    on conflict (user_id) do update set name = excluded.name, phone = excluded.phone,
      address = case when excluded.address <> '' then excluded.address else public.customers.address end,
      area = case when excluded.area <> '' then excluded.area else public.customers.area end, updated_at = now();
    -- and the delivery address goes on their list of addresses (used now, so it comes first next time)
    if v_mode = 'delivery' and v_addr not like 'Map pin %' then
      insert into public.customer_addresses (user_id, address, area) values (auth.uid(), v_addr, v_area)
      on conflict (user_id, lower(address)) do update set used_at = now(),
        area = case when excluded.area <> '' then excluded.area else public.customer_addresses.area end;
    end if;
  end if;
  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'qty')::int;
    if v_qty is null or v_qty < 1 or v_qty > 99 then raise exception 'Each item needs a quantity from 1 to 99.'; end if;
    select * into v_prod from public.products where id = (v_item->>'product_id')::uuid and shop_id = v_shop.id and active and not hidden_by_admin for update;
    if not found then raise exception 'An item is no longer available.'; end if;
    v_opt := null;
    if exists (select 1 from public.product_options where product_id = v_prod.id) then
      select * into v_opt from public.product_options where id = nullif(v_item->>'option_id', '')::uuid and product_id = v_prod.id for update;
      if not found then raise exception 'Choose a % for %.', lower(coalesce(nullif(v_prod.option_label, ''), 'size')), v_prod.name; end if;
      if v_opt.stock = 0 then raise exception '% (%) is sold out.', v_prod.name, v_opt.name; end if;
      if v_opt.stock < v_qty then raise exception '% (%) has only % left.', v_prod.name, v_opt.name, v_opt.stock; end if;
      update public.product_options set stock = stock - v_qty where id = v_opt.id;
      v_price := coalesce(v_opt.sale_price, v_opt.price); v_full := v_opt.price;
    else
      if v_prod.stock = 0 then raise exception '% is sold out.', v_prod.name; end if;
      if v_prod.stock < v_qty then raise exception '% has only % left.', v_prod.name, v_prod.stock; end if;
      update public.products set stock = stock - v_qty where id = v_prod.id;
      v_price := coalesce(v_prod.sale_price, v_prod.price); v_full := v_prod.price;
    end if;
    insert into public.order_items (order_id, product_id, option_id, option_name, name, price, qty, photo_path, was_price)
    values (v_order.id, v_prod.id, v_opt.id, coalesce(v_opt.name, ''), v_prod.name || coalesce(' · ' || v_opt.name, ''), v_price, v_qty, v_prod.photo_path,
            case when v_price < v_full then v_full end);
    v_total := v_total + v_price * v_qty;
  end loop;
  -- a discount code, checked on the real prices; items_total is what's left after it
  if char_length(trim(coalesce(p_customer->>'coupon', ''))) > 0 then
    perform 1 from public.coupons where shop_id = v_shop.id and code = upper(regexp_replace(p_customer->>'coupon', '\s', '', 'g')) for update;
    v_coupon := public.coupon_for(v_shop.id, p_customer->>'coupon', v_total, auth.uid());
    v_discount := public.coupon_discount(v_coupon, v_total);
  end if;
  update public.orders set items_total = v_total - v_discount, discount = v_discount, coupon_id = v_coupon.id, coupon_code = coalesce(v_coupon.code, '')
  where id = v_order.id;
  perform public.notify(v_shop.owner_id, v_order.id, 'new_order', 'New order ' || public.order_code(v_shop.order_prefix, v_order.id),
    v_order.customer_name || ' · ' || public.naira(v_total - v_discount) || case when v_mode = 'pickup' then ' · pick-up' else '' end
      || case when v_note <> '' then ' · note' else '' end, '/?order=' || v_order.id || '#orders');
  insert into public.receipt_emails (order_id, kind) values (v_order.id, 'placed') on conflict do nothing;
  return jsonb_build_object('order_id', v_order.id, 'token', v_order.public_token, 'items_total', v_total - v_discount, 'discount', v_discount,
    'delivery_pending', v_mode = 'delivery' and v_shop.delivery_paid_by = 'customer');
end $$;

-- What a customer sees about their own order (needs the private token from place_order).
create or replace function public.get_order_public(p_token uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('order_id', o.id, 'status', o.status, 'mode', o.mode, 'items_total', o.items_total, 'delivery_fee', o.delivery_fee,
    'delivery_paid_by', o.delivery_paid_by, 'amount_paid', o.amount_paid, 'customer_says_paid', o.customer_says_paid,
    'created_at', o.created_at, 'confirmed_at', o.confirmed_at, 'paid_at', o.paid_at, 'out_at', o.out_at, 'deliver_by', o.deliver_by,
    'received_at', o.received_at, 'received_by', o.received_by, 'done_at', o.done_at,
    'rider_name', case when o.status = 'out' or (o.status = 'delivered' and o.done_at > now() - interval '2 days') then o.rider_name end,
    'rider_phone', case when o.status = 'out' or (o.status = 'delivered' and o.done_at > now() - interval '2 days') then o.rider_phone end,
    'saved', o.customer_id is not null, 'mine', o.customer_id is not null and o.customer_id = auth.uid(),
    'to_pay', o.items_total + case when o.delivery_paid_by = 'customer' then coalesce(o.delivery_fee, 0) else 0 end,
    'items', (select jsonb_agg(jsonb_build_object('name', i.name, 'price', i.price, 'qty', i.qty) order by i.id) from public.order_items i where i.order_id = o.id),
    'shop', jsonb_build_object('name', s.name, 'slug', s.slug, 'bank', s.bank, 'account_number', s.account_number, 'account_name', s.account_name, 'location', s.location),
    'code', public.order_code(s.order_prefix, o.id),
    -- the receipt, once the shop has the money: who it's for, how it was paid, and any refund the customer got back
    'receipt', case when o.status in ('paid', 'out', 'delivered') and o.amount_paid > 0 then jsonb_build_object('customer', o.customer_name,
        'online', exists (select 1 from public.payments pm where pm.order_id = o.id and pm.method = 'online'),
        'refund', (select jsonb_build_object('amount', coalesce(p.owed_amount, p.refund_amount), 'at', p.refund_received_at) from public.problems p
          where p.order_id = o.id and p.refund_received_at is not null and coalesce(p.owed_amount, p.refund_amount) > 0)) end,
    'report_until', case when o.status = 'delivered' then o.done_at + interval '3 days' end,
    'can_report', coalesce(o.customer_id = auth.uid(), false) and public.can_report(o),
    'has_problem', exists (select 1 from public.problems p where p.order_id = o.id),
    'can_chat', coalesce(o.customer_id = auth.uid(), false) and public.can_chat(o),
    'report_block', case when o.customer_id = auth.uid() then public.report_block(auth.uid()) end,
    'pay_by', case when o.status = 'awaiting' and o.amount_paid = 0 and not o.customer_says_paid then o.created_at + interval '48 hours' end,
    'can_cancel', coalesce(o.customer_id = auth.uid(), false) and o.status = 'awaiting' and o.amount_paid = 0 and not o.customer_says_paid,
    'cancel_reason', o.cancel_reason, 'cancel_note', o.cancel_note,
    -- the problem itself, only for the customer who placed the order
    'problem', case when o.customer_id is not null and o.customer_id = auth.uid() then (select jsonb_build_object(
        'kind', p.kind, 'details', p.details, 'photos', to_jsonb(p.photos), 'status', public.problem_status(p),
        'escalated_by', coalesce(p.escalated_by, case when public.problem_status(p) = 'with_shopdesk' and p.status = 'open' then 'no_reply' end),
        'reply', p.reply, 'reply_note', p.reply_note, 'reply_photos', to_jsonb(p.reply_photos), 'refund_amount', p.refund_amount,
        'refund_received_at', p.refund_received_at, 'created_at', p.created_at, 'reply_by', p.created_at + interval '48 hours', 'answered_at', p.answered_at,
        'decision', p.decision, 'decision_note', p.decision_note, 'decided_at', p.decided_at, 'decide_by', public.problem_decide_by(p),
        'owed_amount', p.owed_amount, 'owed_by', p.owed_by, 'owed_sent_at', p.owed_sent_at, 'owed_paid_at', p.owed_paid_at,
        'owed_receipt', p.owed_receipt, 'owed_disputed_at', p.owed_disputed_at, 'owed_cleared_by', p.owed_cleared_by, 'refund_auto', p.refund_auto)
      from public.problems p where p.order_id = o.id) end)
  from public.orders o join public.shops s on s.id = o.shop_id where o.public_token = p_token;
$$;

-- The customer taps "I've sent the money" on their order page. The shop still checks its bank app before marking it paid;
-- if it doesn't confirm within a day, the order shows up in your Needs attention list.
-- Only the account that placed an order can say they've paid or got it, so a shop can't confirm for its customer.
-- (Orders from before accounts have no owner: anyone with the link, except the shop that sold it.)
create or replace function public.customer_order(p_token uuid) returns public.orders
language plpgsql stable security definer set search_path = public as $$
declare v public.orders;
begin
  select * into v from public.orders where public_token = p_token;
  if not found then raise exception 'Order not found.'; end if;
  if exists (select 1 from public.shops where id = v.shop_id and owner_id = auth.uid()) then raise exception 'This order is from your own shop.'; end if;
  if v.customer_id is not null and v.customer_id is distinct from auth.uid() then
    raise exception 'Sign in with the email you ordered with.';
  end if;
  return v;
end $$;

create or replace function public.customer_says_paid(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.customer_order(p_token);
begin
  if v.delivery_by = 'shopdesk' then raise exception 'Pay this order online on this page.'; end if;
  update public.orders set customer_says_paid = true, customer_says_paid_at = coalesce(customer_says_paid_at, now())
  where id = v.id and status in ('awaiting', 'part');
  if not found then raise exception 'This order is already paid or closed.'; end if;
end $$;

-- The customer confirms they got it. Works once it's with the rider (or ready for pick-up), and also after the shop has marked it delivered.
create or replace function public.customer_received(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.customer_order(p_token);
begin
  update public.orders set status = 'delivered', done_at = coalesce(done_at, now()), received_at = now(), received_by = 'customer'
  where id = v.id and (status = 'out' or (status = 'paid' and mode = 'pickup') or (status = 'delivered' and received_by is distinct from 'customer'));
  if not found then raise exception 'This order can''t be marked received yet.'; end if;
  -- the shop sent it again after a problem, and now it's arrived: the problem is sorted
  update public.problems set status = 'sorted', closed_at = now() where order_id = v.id and status = 'answered' and reply = 'resend';
end $$;

-- A signed-in customer's order history, newest first.
create or replace function public.my_orders() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('token', o.public_token, 'order_id', o.id, 'code', public.order_code(s.order_prefix, o.id), 'shop', s.name, 'slug', s.slug,
      'status', o.status, 'mode', o.mode, 'created_at', o.created_at, 'deliver_by', o.deliver_by, 'received_by', o.received_by, 'done_at', o.done_at,
      'problem', (select public.problem_status(p) from public.problems p where p.order_id = o.id),
      'to_pay', o.items_total + case when o.delivery_paid_by = 'customer' then coalesce(o.delivery_fee, 0) else 0 end,
      'items', (select string_agg(i.qty || ' × ' || i.name, ', ' order by i.id) from public.order_items i where i.order_id = o.id)) order by o.created_at desc), '[]'::jsonb)
  from public.orders o join public.shops s on s.id = o.shop_id where auth.uid() is not null and o.customer_id = auth.uid();
$$;

-- Buy again: what the customer bought before (not on cancelled orders), by shop, as each shop sells it now: today's price,
-- what's left, and whether the shop is taking orders. Items the shop no longer sells (or a size it dropped) are left out.
-- Shops with the newest purchase first, up to 20 shops and 12 items each.
create or replace function public.my_past_items() returns jsonb
language sql stable security definer set search_path = public as $$
  with bought as (
    select o.shop_id, i.product_id, i.option_id, max(o.created_at) as last_at
    from public.orders o join public.order_items i on i.order_id = o.id
    where auth.uid() is not null and o.customer_id = auth.uid() and o.status <> 'cancelled' and i.product_id is not null
    group by o.shop_id, i.product_id, i.option_id
  ), now_sold as (
    select b.shop_id, b.last_at, p.id as product_id, x.id as option_id, p.name, x.name as option_name, p.photo_path,
      coalesce(x.price, p.price) as price, case when x.id is not null then x.sale_price else p.sale_price end as sale_price,
      coalesce(x.stock, p.stock) as stock,
      row_number() over (partition by b.shop_id order by b.last_at desc, p.name) as n
    from bought b join public.products p on p.id = b.product_id and p.active and not p.hidden_by_admin
    left join public.product_options x on x.id = b.option_id and x.product_id = p.id
    where case when b.option_id is null then not exists (select 1 from public.product_options y where y.product_id = p.id) else x.id is not null end
  ), per as (
    select shop_id, max(last_at) as last_at,
      jsonb_agg(jsonb_build_object('product_id', product_id, 'option_id', option_id, 'name', name, 'option', option_name, 'photo_path', photo_path,
        'price', price, 'sale_price', sale_price, 'stock', stock) order by last_at desc, name) as items
    from now_sold where n <= 12 group by shop_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('shop', s.name, 'slug', s.slug, 'open', public.shop_open(s) and not public.shop_owes(s.id),
      'last_at', per.last_at, 'items', per.items) order by per.last_at desc), '[]'::jsonb)
  from (select * from per order by last_at desc limit 20) per join public.shops s on s.id = per.shop_id;
$$;

-- What a shop owner spent buying from other shops between two days (Lagos dates, both included), for their report:
-- money they actually paid on orders that weren't cancelled, in total and per shop.
create or replace function public.my_purchases(p_from date, p_to date) returns jsonb
language sql stable security definer set search_path = public as $$
  with b as (
    select s.name, s.slug, o.amount_paid
    from public.orders o join public.shops s on s.id = o.shop_id
    where auth.uid() is not null and o.customer_id = auth.uid() and o.status <> 'cancelled' and o.amount_paid > 0
      and (coalesce(o.paid_at, o.created_at) at time zone 'Africa/Lagos')::date between p_from and p_to
  ), per as (
    select name, slug, sum(amount_paid)::int as spent, count(*)::int as orders from b group by name, slug
  )
  select jsonb_build_object('spent', coalesce((select sum(spent) from per), 0), 'orders', coalesce((select sum(orders) from per), 0),
    'shops', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'slug', slug, 'spent', spent, 'orders', orders) order by spent desc, name) from per), '[]'::jsonb));
$$;

-- Orders placed before signing in are saved to the account using their private links (kept on the customer's phone).
create or replace function public.claim_orders(p_tokens uuid[]) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then raise exception 'Sign in first.'; end if;
  if p_tokens is null or array_length(p_tokens, 1) is null then return 0; end if;
  if array_length(p_tokens, 1) > 50 then raise exception 'Too many orders at once.'; end if;
  -- never an order from your own shop
  update public.orders set customer_id = auth.uid() where public_token = any(p_tokens) and customer_id is null
    and shop_id not in (select id from public.shops where owner_id = auth.uid());
  get diagnostics n = row_count;
  return n;
end $$;

-- "Report this shop". From an order page (or with an order picked) the report names the order, so you see what was ordered and when.
drop function if exists public.report_shop(text, text, text);
create or replace function public.report_shop(p_slug text, p_reason text, p_contact text, p_token uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_shop public.shops; v_order bigint;
begin
  if auth.uid() is null then raise exception 'Sign in to report a shop.'; end if;
  if public.is_blocked(auth.uid()) then raise exception 'Your account is blocked. Contact ShopDesk.'; end if;
  select * into v_shop from public.shops where slug = lower(p_slug);
  if not found then raise exception 'Shop not found.'; end if;
  if char_length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Say what went wrong.'; end if;
  if exists (select 1 from public.reports where shop_id = v_shop.id and reporter_id = auth.uid() and resolved_at is null and message_id is null) then
    raise exception 'You''ve already reported this shop. ShopDesk is on it.'; end if;
  if (select count(*) from public.reports where reporter_id = auth.uid() and created_at > now() - interval '1 day') >= 5 then
    raise exception 'You''ve sent a few reports today. Try again tomorrow.'; end if;
  if (select count(*) from public.reports where shop_id = v_shop.id and created_at > now() - interval '1 hour') >= 20 then raise exception 'Too many reports for this shop right now.'; end if;
  if p_token is not null then
    select id into v_order from public.orders where public_token = p_token and shop_id = v_shop.id and (customer_id is null or customer_id = auth.uid());
  end if;
  insert into public.reports (shop_id, reason, contact, order_id, reporter_id)
  values (v_shop.id, left(trim(p_reason), 500), left(trim(coalesce(p_contact, '')), 80), v_order, auth.uid());
  perform public.notify_admins('report', 'Report · ' || v_shop.name, left(trim(p_reason), 200), '/admin#reports');
end $$;

-- The customer reports a problem: what went wrong, a sentence or two, and up to 3 photos they've uploaded to the order's folder.
create or replace function public.report_problem(p_token uuid, p_kind text, p_details text, p_photos text[] default '{}') returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.customer_order(p_token); ph text; s public.shops; why text;
begin
  if auth.uid() is null or v.customer_id is distinct from auth.uid() then raise exception 'Sign in with the email you ordered with.'; end if;
  if exists (select 1 from public.problems where order_id = v.id) then raise exception 'You''ve already reported this order.'; end if;
  if not public.can_report(v) then raise exception 'You can report up to 3 days after delivery.'; end if;
  why := public.report_block(auth.uid());
  if why is not null then raise exception '%', why; end if;
  if p_kind is null or p_kind not in ('not_arrived', 'wrong_item', 'damaged', 'missing_item', 'other') then raise exception 'Choose what went wrong.'; end if;
  if char_length(trim(coalesce(p_details, ''))) < 10 then raise exception 'Say what happened.'; end if;
  if cardinality(coalesce(p_photos, '{}')) > 3 then raise exception 'Add up to 3 photos.'; end if;
  -- evidence: a photo of what arrived, for a wrong, damaged or missing item
  if p_kind in ('wrong_item', 'damaged', 'missing_item') and cardinality(coalesce(p_photos, '{}')) = 0 then raise exception 'Add a photo of what you got.'; end if;
  foreach ph in array coalesce(p_photos, '{}') loop
    if ph !~ ('^' || v.id || '/c-[0-9a-f-]{36}\.jpg$') then raise exception 'A photo didn''t attach. Add it again.'; end if;
  end loop;
  insert into public.problems (order_id, shop_id, customer_id, kind, details, photos)
  values (v.id, v.shop_id, auth.uid(), p_kind, left(trim(p_details), 600), coalesce(p_photos, '{}'));
  select * into s from public.shops where id = v.shop_id;
  perform public.notify(s.owner_id, v.id, 'problem', 'Problem · ' || public.order_code(s.order_prefix, v.id),
    public.kind_text(p_kind) || '. Answer by ' || public.lagos_time(now() + interval '48 hours') || '.', '/?order=' || v.id || '#orders');
end $$;

-- The customer answers the shop: it's sorted, the refund arrived, or ask ShopDesk to decide (once the shop has answered or 48 hours have passed).
create or replace function public.problem_customer(p_token uuid, p_action text) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.customer_order(p_token); pr public.problems; st text; s public.shops; c text; su text;
begin
  if auth.uid() is null or v.customer_id is distinct from auth.uid() then raise exception 'Sign in with the email you ordered with.'; end if;
  select * into pr from public.problems where order_id = v.id for update;
  if not found then raise exception 'There''s no problem on this order.'; end if;
  select * into s from public.shops where id = v.shop_id;
  c := public.order_code(s.order_prefix, v.id);
  su := '/?order=' || v.id || '#orders';
  st := public.problem_status(pr);
  -- a refund you ordered: the customer confirms it arrived (the shop's page takes orders again), or says it didn't (you look)
  if p_action = 'refund_received' and pr.owed_amount is not null and pr.owed_paid_at is null then
    update public.problems set owed_paid_at = now(), owed_cleared_by = 'customer', refund_received_at = coalesce(refund_received_at, now()) where id = pr.id;
    perform public.notify(s.owner_id, v.id, 'refund_ok', 'Refund confirmed · ' || c, v.customer_name || ' got the ' || public.naira(pr.owed_amount) || ' refund.', su);
    return;
  end if;
  if p_action = 'refund_missing' then
    if pr.owed_amount is null or pr.owed_sent_at is null then raise exception 'The shop hasn''t said it sent the refund yet.'; end if;
    if pr.owed_disputed_at is not null and pr.owed_paid_at is null then raise exception 'ShopDesk is already on it.'; end if;
    if pr.owed_paid_at is not null and (pr.owed_cleared_by <> 'auto' or pr.owed_paid_at < now() - interval '7 days') then raise exception 'This refund is closed. Contact ShopDesk.'; end if;
    update public.problems set owed_disputed_at = now(), owed_paid_at = null, owed_cleared_by = null where id = pr.id;
    perform public.notify(s.owner_id, v.id, 'refund_missing', 'Refund not received · ' || c, v.customer_name || ' says the refund didn''t arrive. ShopDesk will check.', su);
    perform public.notify_admins('admin_refund', 'Refund disputed · ' || c, s.name || ' · ' || public.naira(pr.owed_amount), '/admin#problems');
    return;
  end if;
  if st in ('sorted', 'decided') then raise exception 'This problem is already closed.'; end if;
  if p_action = 'sorted' then
    update public.problems set status = 'sorted', closed_at = now() where id = pr.id;
    perform public.notify(s.owner_id, v.id, 'problem_sorted', 'Sorted · ' || c, v.customer_name || ' says it''s sorted.', su);
  elsif p_action = 'keep_item' then
    -- the shop asked for it back; the customer keeps it instead, so there's no refund
    if pr.reply is distinct from 'return' or pr.return_got_at is not null then raise exception 'The shop hasn''t asked for it back.'; end if;
    update public.problems set status = 'sorted', closed_at = now() where id = pr.id;
    perform public.notify(s.owner_id, v.id, 'problem_sorted', 'Sorted · ' || c, v.customer_name || ' is keeping it. No refund.', su);
  elsif p_action = 'refund_received' then
    if pr.reply is distinct from 'refund' then raise exception 'The shop hasn''t sent a refund.'; end if;
    update public.problems set status = 'sorted', refund_received_at = now(), closed_at = now() where id = pr.id;
    perform public.notify(s.owner_id, v.id, 'refund_ok', 'Refund confirmed · ' || c, v.customer_name || ' got the refund.', su);
  elsif p_action = 'escalate' then
    if st = 'open' then raise exception 'The shop has until % to answer.', public.lagos_time(pr.created_at + interval '48 hours'); end if;
    if st = 'with_shopdesk' then raise exception 'ShopDesk is already on it.'; end if;
    update public.problems set status = 'with_shopdesk', escalated_at = now(), escalated_by = 'customer' where id = pr.id;
    perform public.notify(s.owner_id, v.id, 'problem_escalated', 'ShopDesk is deciding · ' || c, 'The customer asked ShopDesk to decide.', su);
    perform public.notify_admins('admin_problem', 'Problem needs you · ' || c, s.name || ' · ' || public.kind_text(pr.kind), '/admin#problems');
  else
    raise exception 'Choose what to do.';
  end if;
end $$;

-- Cancelled orders: their items go back on sale. A line with a choice goes back to that choice; a line for a choice the
-- shop has since removed has nowhere to go. Lines are added up first, so the same product twice in one order counts twice.
-- The products are locked first, in the same order everything else locks them (product, then choice).
create or replace function public.restock(p_orders bigint[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform 1 from public.products where id in (select product_id from public.order_items where order_id = any(p_orders)) order by id for update;
  update public.product_options po set stock = po.stock + i.qty
  from (select option_id, sum(qty)::int qty from public.order_items where order_id = any(p_orders) and option_id is not null group by option_id) i
  where po.id = i.option_id;
  update public.products p set stock = p.stock + i.qty
  from (select product_id, sum(qty)::int qty from public.order_items
        where order_id = any(p_orders) and option_id is null and option_name = '' and product_id is not null group by product_id) i
  where p.id = i.product_id and not exists (select 1 from public.product_options o where o.product_id = p.id);
end $$;

-- The customer cancels an unpaid order (before saying they've paid). The items go back on sale.
create or replace function public.customer_cancel(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.customer_order(p_token);
begin
  if auth.uid() is null or v.customer_id is distinct from auth.uid() then raise exception 'Sign in with the email you ordered with.'; end if;
  if v.status <> 'awaiting' or v.amount_paid > 0 then raise exception 'Only unpaid orders can be cancelled.'; end if;
  if v.customer_says_paid then raise exception 'You said you''ve paid. Message the shop.'; end if;
  perform public.restock(array[v.id]);
  update public.orders set status = 'cancelled', done_at = now(), cancel_reason = 'customer' where id = v.id;
end $$;

-- ---------- chat and alerts ----------
-- Chat inside an order. The shop and the customer who placed it can write; photos go in the order's private folder.
create or replace function public.send_message(p_order bigint, p_body text, p_photo text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders; s public.shops; who text; m public.messages; b text := left(trim(coalesce(p_body, '')), 1000); c text; f text;
begin
  select * into v from public.orders where id = p_order;
  if not found then raise exception 'Order not found.'; end if;
  select * into s from public.shops where id = v.shop_id;
  if s.owner_id = auth.uid() then who := 'shop';
  elsif v.customer_id is not null and v.customer_id = auth.uid() then who := 'customer';
  else raise exception 'Order not found.'; end if;
  if who = 'customer' and public.is_blocked(auth.uid()) then raise exception 'Your account can''t send messages. Contact ShopDesk.'; end if;
  if not public.can_chat(v) then raise exception 'Chat is closed for this order.'; end if;
  if b = '' and p_photo is null then raise exception 'Write a message.'; end if;
  if p_photo is not null and p_photo !~ ('^' || v.id || '/m-[0-9a-f-]{36}\.jpg$') then raise exception 'That photo can''t be sent. Try again.'; end if;
  if (select count(*) from public.messages where order_id = v.id and sender = who and created_at > now() - interval '1 minute') >= 20 then
    raise exception 'Slow down a little.'; end if;
  -- a shop sending an account number that isn't its own: a scam warning sign for you (the customer sees a warning too)
  if who = 'shop' and exists (select 1 from regexp_matches(regexp_replace(b, '[\s.-]', '', 'g'), '\d+', 'g') x
                              where char_length(x[1]) = 10 and x[1] <> regexp_replace(s.account_number, '\D', '', 'g')) then
    f := 'other_account';
  end if;
  insert into public.messages (order_id, shop_id, customer_id, sender, body, photo, flag) values (v.id, v.shop_id, v.customer_id, who, b, p_photo, f) returning * into m;
  c := public.order_code(s.order_prefix, v.id);
  if f is not null then
    insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'other_account', s.id, left('Order ' || c || ': ' || b, 300));
    perform public.notify_admins('admin_flag', 'Possible scam · ' || s.name, c || ': sent a different account number in chat.', '/admin#attention');
  end if;
  if who = 'shop' then
    perform public.notify(v.customer_id, v.id, 'message', s.name, case when b = '' then 'Photo' else b end, '/o/' || v.public_token || '#chat');
  else
    perform public.notify(s.owner_id, v.id, 'message', v.customer_name || ' · ' || c, case when b = '' then 'Photo' else b end, '/?chat=' || v.id || '#orders');
  end if;
  return to_jsonb(m);
end $$;

-- Report one message from the other side (rude, threatening, a scam...). You see it with the whole chat.
create or replace function public.report_message(p_message bigint, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare m public.messages; v public.orders; s public.shops; who text;
begin
  select * into m from public.messages where id = p_message;
  if not found then raise exception 'Message not found.'; end if;
  select * into v from public.orders where id = m.order_id;
  select * into s from public.shops where id = m.shop_id;
  if s.owner_id = auth.uid() then who := 'shop';
  elsif v.customer_id is not null and v.customer_id = auth.uid() then who := 'customer';
  else raise exception 'Message not found.'; end if;
  if m.sender = who then raise exception 'You can''t report your own message.'; end if;
  if m.sender = 'shopdesk' then raise exception 'That message is from ShopDesk.'; end if;
  if char_length(trim(coalesce(p_reason, ''))) < 3 then raise exception 'Say what''s wrong with it.'; end if;
  if exists (select 1 from public.reports where message_id = m.id and reporter_id = auth.uid()) then raise exception 'You''ve already reported this message.'; end if;
  if (select count(*) from public.reports where reporter_id = auth.uid() and created_at > now() - interval '1 day') >= 10 then
    raise exception 'You''ve sent a lot of reports today. Try again tomorrow.'; end if;
  insert into public.reports (shop_id, reason, order_id, reporter_id, message_id, about)
  values (s.id, left(trim(p_reason), 500), v.id, auth.uid(), m.id, case when m.sender = 'shop' then 'shop' else 'customer' end);
  perform public.notify_admins('report', 'Message reported · ' || s.name, left(trim(p_reason), 200), '/admin#reports');
end $$;
-- Marks your alerts as seen: all of them, one order's, or one kind (for example the messages in a chat you opened).
create or replace function public.mark_read(p_order bigint default null, p_kind text default null) returns void
language sql security definer set search_path = public as $$
  update public.notifications set read_at = now() where user_id = auth.uid() and read_at is null
    and (p_order is null or order_id = p_order) and (p_kind is null or kind = p_kind);
$$;

-- A phone turns alerts on or off. One account can have up to 10 phones and browsers.
create or replace function public.save_push_sub(p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Sign in first.'; end if;
  if p_endpoint is null or p_endpoint !~ '^https://' or char_length(p_endpoint) > 1000
     or char_length(coalesce(p_p256dh, '')) not between 40 and 200 or char_length(coalesce(p_auth, '')) not between 10 and 100 then
    raise exception 'Alerts couldn''t be turned on. Try again.'; end if;
  insert into public.push_subs (user_id, endpoint, p256dh, auth) values (auth.uid(), p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth, last_seen_at = now();
  delete from public.push_subs where user_id = auth.uid()
    and id not in (select id from public.push_subs where user_id = auth.uid() order by last_seen_at desc, id desc limit 10);
end $$;
create or replace function public.delete_push_sub(p_endpoint text) returns void
language sql security definer set search_path = public as $$
  delete from public.push_subs where endpoint = p_endpoint and user_id = auth.uid();
$$;

-- For the push sender only (it connects to the database directly; the app can't call these).
-- push_claim takes the alerts not sent yet, with the phones of the people they're for. Alerts older than an hour are skipped.
create or replace function public.push_claim(p_limit int default 100) returns jsonb
language plpgsql security definer set search_path = public as $$
declare out jsonb;
begin
  update public.notifications set pushed_at = now() where pushed_at is null and created_at < now() - interval '1 hour';
  if random() < 0.02 then delete from public.notifications where created_at < now() - interval '90 days'; end if;
  with c as (
    update public.notifications n set pushed_at = now()
    where n.id in (select id from public.notifications where pushed_at is null order by id limit greatest(1, least(coalesce(p_limit, 100), 500)) for update skip locked)
    returning n.*)
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'user_id', c.user_id, 'order_id', c.order_id, 'kind', c.kind, 'title', c.title, 'body', c.body, 'url', c.url,
      'subs', (select coalesce(jsonb_agg(jsonb_build_object('endpoint', ps.endpoint, 'p256dh', ps.p256dh, 'auth', ps.auth)), '[]'::jsonb)
               from public.push_subs ps where ps.user_id = c.user_id)) order by c.id), '[]'::jsonb) into out from c;
  return out;
end $$;
create or replace function public.push_drop(p_endpoints text[]) returns void
language sql security definer set search_path = public as $$
  delete from public.push_subs where endpoint = any(coalesce(p_endpoints, '{}'));
$$;
create or replace function public.push_key() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('public_key', public_key, 'private_jwk', private_jwk) from public.push_keys where id = 1;
$$;
create or replace function public.push_key_init(p_public text, p_jwk jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  insert into public.push_keys (id, public_key, private_jwk) values (1, p_public, p_jwk) on conflict (id) do nothing;
  return public.push_key();
end $$;

-- ---------- email backup ----------
-- If something happens and you haven't had ShopDesk open for 10 minutes, one email lists what you missed (with a button
-- straight to it). Fair to everyone's inbox: at most one email every 30 minutes and 10 a day, nothing older than a day,
-- each alert in one email at most, and a "Stop these emails" link in every one (also a switch in the app).

-- The app says "I'm open" when it opens, when it comes back into view, and every few minutes while on screen.
create or replace function public.seen_app() returns void
language sql security definer set search_path = public as $$
  insert into public.email_settings (user_id, seen_at) values (auth.uid(), now())
  on conflict (user_id) do update set seen_at = now() where email_settings.seen_at is null or email_settings.seen_at < now() - interval '30 seconds';
$$;
-- The switch in the app (My orders for customers, the Shop tab for shops).
create or replace function public.my_email_settings() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('on', coalesce((select emails_on from public.email_settings where user_id = auth.uid()), true),
    'email', (select email from auth.users where id = auth.uid()));
$$;
create or replace function public.set_email_alerts(p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Sign in first.'; end if;
  insert into public.email_settings (user_id, emails_on) values (auth.uid(), coalesce(p_on, true))
  on conflict (user_id) do update set emails_on = coalesce(p_on, true), updated_at = now();
end $$;
-- The "Stop these emails" page: works from the link in an email without signing in. p_on null only reads.
create or replace function public.email_by_token(p_token uuid, p_on boolean default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.email_settings; m text;
begin
  if p_on is null then select * into e from public.email_settings where token = p_token;
  else update public.email_settings set emails_on = p_on, updated_at = now() where token = p_token returning * into e; end if;
  if not found then raise exception 'This link has expired.'; end if;
  select email into m from auth.users where id = e.user_id;
  -- show the address only partly (b***@gmail.com): the link may have been forwarded
  return jsonb_build_object('on', e.emails_on, 'email', regexp_replace(coalesce(m, ''), '^(.).*(@.*)$', '\1***\2'));
end $$;

-- For the push sender only. Takes the people who have alerts waiting (older than 10 minutes, not read, and newer than
-- the last time they opened ShopDesk), marks those alerts as emailed and returns them with each person's address.
create or replace function public.email_claim(p_limit int default 20) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u record; e public.email_settings; a jsonb; out jsonb := '[]'::jsonb; today date := (now() at time zone 'Africa/Lagos')::date;
  sh public.shops;
begin
  for u in
    select n.user_id from public.notifications n left join public.email_settings s on s.user_id = n.user_id
    where n.emailed_at is null and n.read_at is null and n.created_at < now() - interval '10 minutes' and n.created_at > now() - interval '24 hours'
      and coalesce(s.emails_on, true) and (s.seen_at is null or s.seen_at < n.created_at)
      and (s.sent_at is null or s.sent_at < now() - interval '30 minutes') and (s.sent_day is distinct from today or s.sent_today < 10)
    group by n.user_id order by min(n.id) limit greatest(1, least(coalesce(p_limit, 20), 100))
  loop
    insert into public.email_settings (user_id) values (u.user_id) on conflict (user_id) do nothing;
    select * into e from public.email_settings where user_id = u.user_id for update skip locked;
    -- another run is sending to this person right now, or just did
    if not found or (e.sent_at is not null and e.sent_at > now() - interval '30 minutes') then continue; end if;
    with c as (
      update public.notifications n set emailed_at = now()
      where n.id in (select id from public.notifications where user_id = u.user_id and emailed_at is null and read_at is null
        and created_at > now() - interval '24 hours' and (e.seen_at is null or created_at > e.seen_at) order by id limit 50 for update skip locked)
      returning n.*)
    select jsonb_agg(jsonb_build_object('id', c.id, 'kind', c.kind, 'title', c.title, 'body', c.body, 'url', c.url, 'at', c.created_at) order by c.id) into a from c;
    if a is null then continue; end if;
    update public.email_settings set sent_at = now(), sent_today = case when sent_day = today then sent_today + 1 else 1 end, sent_day = today
    where user_id = u.user_id;
    select * into sh from public.shops where owner_id = u.user_id;
    out := out || jsonb_build_array(jsonb_build_object('user_id', u.user_id, 'email', (select email from auth.users where id = u.user_id), 'token', e.token,
      'who', case when sh.id is not null then 'shop' when exists (select 1 from public.admins where user_id = u.user_id) then 'admin' else 'customer' end,
      'shop', sh.name, 'alerts', a));
  end loop;
  return out;
end $$;
-- An email that didn't go out: its alerts wait for the next one (in 30 minutes).
create or replace function public.email_unclaim(p_user uuid, p_ids bigint[]) returns void
language sql security definer set search_path = public as $$
  update public.notifications set emailed_at = null where user_id = p_user and id = any(coalesce(p_ids, '{}'));
  update public.email_settings set sent_today = greatest(sent_today - 1, 0) where user_id = p_user;
$$;

-- ---------- vendors: moving an order along ----------
create or replace function public.owned_order(p_order bigint) returns public.orders
language plpgsql security definer set search_path = public as $$
declare v public.orders;
begin
  select * into v from public.orders where id = p_order and shop_id = public.my_shop_id() for update;
  if not found then raise exception 'Order not found.'; end if;
  return v;
end $$;

create or replace function public.set_delivery_fee(p_order bigint, p_fee int) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if v.mode <> 'delivery' then raise exception 'This order is a pick-up.'; end if;
  if v.status not in ('awaiting', 'part') then raise exception 'The fee is locked once paid.'; end if;
  if p_fee is null or p_fee < 0 or p_fee > 1000000 then raise exception 'Enter a delivery fee in naira.'; end if;
  -- with ShopDesk Delivery on, new deliveries go with a courier the shop picks (orders confirmed before keep their fee)
  if public.delivery_on_for(v.shop_id) and (v.delivery_fee is null or v.delivery_by = 'shopdesk') then
    raise exception 'Pick a courier: deliveries go with ShopDesk Delivery.'; end if;
  update public.orders set delivery_fee = p_fee, delivery_by = 'shop', delivery_quote = null, confirmed_at = coalesce(confirmed_at, now()) where id = v.id;
end $$;

-- The shop confirms it has the order and the price is right (orders with a customer-paid delivery fee are confirmed by setting the fee).
create or replace function public.confirm_order(p_order bigint) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if v.status = 'cancelled' then raise exception 'This order was cancelled.'; end if;
  if v.mode = 'delivery' and v.delivery_paid_by = 'customer' and v.delivery_fee is null then raise exception 'Set the delivery fee first.'; end if;
  if v.mode = 'delivery' and v.delivery_by <> 'shopdesk' and v.confirmed_at is null and public.delivery_on_for(v.shop_id) then raise exception 'Pick a courier first.'; end if;
  update public.orders set confirmed_at = coalesce(confirmed_at, now()) where id = v.id;
end $$;

-- Handing a paid order to a dispatch rider: the rider's name and number and the delivery time are required, so the customer can call the rider and knows when to expect it.
-- Changing the time later is allowed, but it's written to your audit log.
-- Packing checklist: tick each item as it goes in the bag. Every item must be ticked before the order goes out.
create or replace function public.pack_item(p_item bigint, p_packed boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_order bigint; v public.orders;
begin
  select order_id into v_order from public.order_items where id = p_item;
  if v_order is null then raise exception 'Item not found.'; end if;
  v := public.owned_order(v_order);
  if v.status not in ('awaiting', 'part', 'paid') then raise exception 'This order has already gone out.'; end if;
  update public.order_items set packed = coalesce(p_packed, false) where id = p_item;
end $$;

-- An optional photo of the packed order, the shop's proof of what was sent (only the shop, the customer if there's a problem, and you see it).
create or replace function public.set_packing_photo(p_order bigint, p_path text) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if p_path is not null and p_path !~ ('^' || v.id || '/pack-[0-9a-f-]{36}\.jpg$') then raise exception 'That photo can''t be used. Take it again.'; end if;
  update public.orders set packing_photo = p_path where id = v.id;
end $$;

create or replace function public.hand_to_rider(p_order bigint, p_rider_name text, p_rider_phone text, p_deliver_by timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if v.mode <> 'delivery' then raise exception 'This is a pick-up order.'; end if;
  if v.delivery_by = 'shopdesk' then raise exception 'Book the courier for this order.'; end if;
  if v.status not in ('paid', 'out') then raise exception 'Only paid orders can go out.'; end if;
  if v.status = 'paid' and exists (select 1 from public.order_items where order_id = v.id and not packed) then raise exception 'Tick every item as packed first.'; end if;
  if char_length(trim(coalesce(p_rider_name, ''))) < 2 then raise exception 'Enter the rider''s name.'; end if;
  -- the customer taps "Call rider", so it must be a Nigerian mobile number that rings (0803 123 4567, +234 803 123 4567)
  if regexp_replace(coalesce(p_rider_phone, ''), '\D', '', 'g') !~ '^(234|0)?[789][01][0-9]{8}$' then raise exception 'Check the rider''s number, like 0803 123 4567.'; end if;
  if p_deliver_by is null or p_deliver_by < now() - interval '5 minutes' or p_deliver_by > now() + interval '14 days' then raise exception 'Pick a delivery time within 14 days.'; end if;
  if v.status = 'out' and v.deliver_by is distinct from p_deliver_by then
    insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'delivery_moved', v.shop_id,
      'Order #' || v.id || ': promised ' || to_char(v.deliver_by at time zone 'Africa/Lagos', 'Dy DD Mon HH24:MI') || ', now ' || to_char(p_deliver_by at time zone 'Africa/Lagos', 'Dy DD Mon HH24:MI'));
  end if;
  update public.orders set status = 'out', out_at = coalesce(out_at, now()), rider_name = left(trim(p_rider_name), 60), rider_phone = left(trim(p_rider_phone), 20),
    deliver_by = p_deliver_by, confirmed_at = coalesce(confirmed_at, now()) where id = v.id;
end $$;

-- A paid pick-up order is packed and waiting; the customer sees from when they can collect it.
create or replace function public.mark_ready(p_order bigint, p_ready_by timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if v.mode <> 'pickup' then raise exception 'This is a delivery order.'; end if;
  if v.status not in ('paid', 'out') then raise exception 'Only paid orders can be made ready.'; end if;
  if v.status = 'paid' and exists (select 1 from public.order_items where order_id = v.id and not packed) then raise exception 'Tick every item as packed first.'; end if;
  if p_ready_by is null or p_ready_by < now() - interval '5 minutes' or p_ready_by > now() + interval '14 days' then raise exception 'Pick a time within 14 days.'; end if;
  update public.orders set status = 'out', out_at = coalesce(out_at, now()), deliver_by = p_ready_by, confirmed_at = coalesce(confirmed_at, now()) where id = v.id;
end $$;

create or replace function public.confirm_payment(p_order bigint, p_method text default 'tap', p_amount int default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); v_shop public.shops; v_due int; v_amt int;
begin
  select * into v_shop from public.shops where id = v.shop_id;
  if v.status not in ('awaiting', 'part') then raise exception 'This order is already paid or closed.'; end if;
  if v.mode = 'delivery' and v.delivery_paid_by = 'customer' and v.delivery_fee is null then raise exception 'Set the delivery fee first.'; end if;
  if v.delivery_by = 'shopdesk' then raise exception 'The customer pays this order online. It shows as paid the moment they do.'; end if;
  v_due := v.items_total + case when v.delivery_paid_by = 'customer' then coalesce(v.delivery_fee, 0) else 0 end - v.amount_paid;
  v_amt := coalesce(p_amount, v_due);
  if v_amt <= 0 or v_amt > v_due then raise exception 'Enter an amount up to %.', public.naira(v_due); end if;
  if v_amt < v_due and not v_shop.allow_part_payment then raise exception 'Part payments are off. Ask for the full %.', public.naira(v_due); end if;
  insert into public.payments (order_id, shop_id, amount, method) values (v.id, v.shop_id, v_amt, coalesce(p_method, 'tap'));
  update public.orders set amount_paid = amount_paid + v_amt, customer_says_paid = false, confirmed_at = coalesce(confirmed_at, now()),
    status = case when v_amt >= v_due then 'paid' else 'part' end,
    paid_at = case when v_amt >= v_due then now() else paid_at end
  where id = v.id;
  return jsonb_build_object('paid', v_amt, 'left', v_due - v_amt);
end $$;

create or replace function public.mark_customer_says_paid(p_order bigint) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  update public.orders set customer_says_paid = true, customer_says_paid_at = coalesce(customer_says_paid_at, now()) where id = v.id and status in ('awaiting', 'part');
end $$;

create or replace function public.advance_order(p_order bigint) returns text
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); v_next text;
begin
  if v.status = 'paid' and v.mode = 'delivery' then raise exception 'Hand it to a rider first.'; end if;
  if v.status = 'paid' and exists (select 1 from public.order_items where order_id = v.id and not packed) then raise exception 'Tick every item as packed first.'; end if;
  v_next := case when v.status in ('paid', 'out') then 'delivered' else null end;
  if v_next is null then raise exception 'Only paid orders can move on.'; end if;
  update public.orders set status = v_next, done_at = now(), received_by = 'shop' where id = v.id;
  return v_next;
end $$;

-- Cancelling an unpaid order puts its items back on the shelf. The shop gives a reason, which the customer sees.
drop function if exists public.cancel_order(bigint);
create or replace function public.cancel_order(p_order bigint, p_reason text default 'other', p_note text default '') returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if v.status <> 'awaiting' or v.amount_paid > 0 then raise exception 'Only unpaid orders can be cancelled.'; end if;
  if coalesce(p_reason, '') not in ('out_of_stock', 'cant_deliver', 'customer_asked', 'other') then raise exception 'Choose why you''re cancelling.'; end if;
  -- the customer says the money is sent: check your bank app first; you can cancel a day after they said it
  if v.customer_says_paid and v.customer_says_paid_at > now() - interval '1 day' then
    raise exception 'The customer says they''ve paid. Check your bank app first.'; end if;
  perform public.restock(array[v.id]);
  update public.orders set status = 'cancelled', done_at = now(), cancel_reason = p_reason, cancel_note = left(trim(coalesce(p_note, '')), 200) where id = v.id;
end $$;

create or replace function public.add_stock(p_product uuid, p_qty int) returns int
language plpgsql security definer set search_path = public as $$
declare v int; v_label text;
begin
  if p_qty is null or p_qty < 1 or p_qty > 100000 then raise exception 'Enter how many came in.'; end if;
  select coalesce(nullif(p.option_label, ''), 'size') into v_label from public.products p
  where p.id = p_product and exists (select 1 from public.product_options o where o.product_id = p.id);
  if found then raise exception 'Add stock to each % instead.', lower(v_label); end if;
  update public.products set stock = stock + p_qty where id = p_product and shop_id = public.my_shop_id() returning stock into v;
  if v is null then raise exception 'Product not found.'; end if;
  return v;
end $$;

-- New stock for one choice (a size, a colour...). Returns that choice's stock.
create or replace function public.add_option_stock(p_option uuid, p_qty int) returns int
language plpgsql security definer set search_path = public as $$
declare v int;
begin
  if p_qty is null or p_qty < 1 or p_qty > 100000 then raise exception 'Enter how many came in.'; end if;
  perform 1 from public.products where id = (select product_id from public.product_options where id = p_option) for update;
  update public.product_options set stock = stock + p_qty where id = p_option and shop_id = public.my_shop_id() returning stock into v;
  if v is null then raise exception 'Product not found.'; end if;
  return v;
end $$;

-- A shop deletes a product for good. Past orders keep its name, price, size and photo (they're copied onto each order line).
-- Not while an open order has it (the stock is held for that order), and not one ShopDesk hid (that stays for the record).
create or replace function public.delete_product(p_product uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v public.products;
begin
  select * into v from public.products where id = p_product and shop_id = public.my_shop_id() for update;
  if not found then raise exception 'That product isn''t in your shop. Refresh the page.'; end if;
  if v.hidden_by_admin then raise exception 'ShopDesk hid this product, so it stays. Message ShopDesk about it.'; end if;
  if exists (select 1 from public.order_items i join public.orders o on o.id = i.order_id
             where i.product_id = v.id and o.status in ('awaiting', 'part', 'paid', 'out')) then
    raise exception '% is in an order that isn''t finished yet. Hide it now, and delete it once that order is delivered or cancelled.', v.name;
  end if;
  delete from public.products where id = v.id;
end $$;

-- A product with choices: its price is the lowest choice's price and its stock all of theirs added up, so lists, counts
-- and Running low keep working. Its own sale price is cleared: each choice has its own.
create or replace function public.product_options_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare v uuid := coalesce(new.product_id, old.product_id);
begin
  update public.products p set price = x.price, stock = x.stock, sale_price = null
  from (select min(price) price, sum(stock)::int stock from public.product_options where product_id = v having count(*) > 0) x
  where p.id = v and (p.price, p.stock, p.sale_price) is distinct from (x.price, x.stock, null::int);
  return null;
end $$;
drop trigger if exists product_options_sync on public.product_options;
create trigger product_options_sync after insert or update or delete on public.product_options for each row execute function public.product_options_sync();

-- A whole number from the app's form, or null when it's missing or not a number.
create or replace function public.json_int(j jsonb) returns int
language sql immutable set search_path = public as $$
  select case when jsonb_typeof(j) = 'number' and j::text::numeric between -2000000000 and 2000000000 then round(j::text::numeric)::int end;
$$;

-- Adds a product, or changes one, in a single step: name, photo, price and sale price, when to warn, and its choices
-- (what they're called, and each one's name, price, sale price and stock). Prices can change any time; orders already
-- placed keep the prices they were placed at. p is
--   { name, description, photo_path, price, sale_price, stock, low_at, option_label, options: [{ id, name, price, sale_price, stock }] }
-- With choices, price, sale_price and stock come from them. A stock left out (null) stays as it is; anything new needs one.
-- A description left out stays as it is (an empty one removes it).
-- A choice left out of the list is removed (orders keep its name). Returns the product's id.
create or replace function public.save_product(p_product uuid, p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_shop uuid := public.my_shop_id(); v public.products; v_opts jsonb := coalesce(nullif(p->'options', 'null'::jsonb), '[]'::jsonb); o jsonb;
  v_name text := trim(coalesce(p->>'name', '')); v_photo text := trim(coalesce(p->>'photo_path', ''));
  v_label text := trim(coalesce(p->>'option_label', '')); v_price int; v_sale int; v_stock int; v_low int; v_desc text;
  v_oname text; v_oprice int; v_osale int; v_ostock int; v_oid uuid; v_seen text[] := '{}'; v_keep uuid[]; i int := 0;
  UUID_RE constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
begin
  if v_shop is null then raise exception 'Set up your shop first.'; end if;
  if p_product is not null then
    select * into v from public.products where id = p_product and shop_id = v_shop for update;
    if not found then raise exception 'That product isn''t in your shop. Refresh the page.'; end if;
  end if;
  if char_length(v_name) = 0 then raise exception 'Give the product a name.'; end if;
  if char_length(v_name) > 60 then raise exception 'Shorten the name to 60 letters or fewer.'; end if;
  v_desc := case when p ? 'description' then trim(coalesce(p->>'description', '')) else coalesce(v.description, '') end;
  if char_length(v_desc) > 300 then raise exception 'Shorten the description to 300 letters or fewer.'; end if;
  if v_photo = '' then v_photo := coalesce(v.photo_path, ''); end if;
  if v_photo = '' then raise exception 'Add a photo. Customers want to see what they''re buying.'; end if;
  if v_photo is distinct from v.photo_path and (split_part(v_photo, '/', 1) <> v_shop::text or char_length(v_photo) not between 5 and 200) then
    raise exception 'Upload the photo again.'; end if;
  v_low := coalesce(public.json_int(p->'low_at'), v.low_at, 2);
  if v_low not between 0 and 100000 then raise exception 'Enter when to warn you as a number, like 3.'; end if;
  if jsonb_typeof(v_opts) <> 'array' then raise exception 'Something in the form isn''t right. Check it and try again.'; end if;
  if jsonb_array_length(v_opts) > 20 then raise exception 'A product can have up to 20 choices.'; end if;

  if jsonb_array_length(v_opts) = 0 then
    v_label := '';
    v_price := public.json_int(p->'price');
    if v_price is null or v_price < 1 then raise exception 'Enter a price in naira.'; end if;
    if v_price > 100000000 then raise exception 'The price can be up to ₦100,000,000.'; end if;
    v_sale := public.json_int(p->'sale_price');
    if v_sale is not null and (v_sale < 1 or v_sale >= v_price) then
      raise exception 'The sale price must be less than the price (%).', public.naira(v_price); end if;
    v_stock := public.json_int(p->'stock');
    if v_stock is null and (p_product is null or exists (select 1 from public.product_options where product_id = p_product)) then
      raise exception 'Enter how many you have (0 is fine).'; end if;
    if v_stock not between 0 and 1000000 then raise exception 'Enter how many you have, from 0 to 1,000,000.'; end if;
  else
    v_label := coalesce(nullif(v_label, ''), 'Size');
    if char_length(v_label) > 20 then raise exception 'Use a shorter word for the choices, like Size or Colour.'; end if;
    -- placeholders for a new product: the choices set its real price and stock just below
    v_price := least(greatest(coalesce((select min(public.json_int(e->'price')) from jsonb_array_elements(v_opts) e), 1), 1), 100000000);
    v_stock := 0;
  end if;

  if p_product is null then
    insert into public.products (shop_id, name, description, price, sale_price, stock, low_at, photo_path, option_label)
    values (v_shop, v_name, v_desc, v_price, v_sale, v_stock, v_low, v_photo, v_label) returning * into v;
  else
    update public.products set name = v_name, description = v_desc, photo_path = v_photo, low_at = v_low, option_label = v_label, sale_price = v_sale,
      price = case when jsonb_array_length(v_opts) = 0 then v_price else price end,
      stock = case when jsonb_array_length(v_opts) = 0 then coalesce(v_stock, stock) else stock end
    where id = v.id returning * into v;
  end if;

  -- the choices: removed ones go, the rest are changed or added in the order given
  v_keep := array(select (e->>'id')::uuid from jsonb_array_elements(v_opts) e where e->>'id' ~ UUID_RE);
  delete from public.product_options where product_id = v.id and not (id = any(v_keep));
  for o in select * from jsonb_array_elements(v_opts) loop
    i := i + 1;
    if jsonb_typeof(o) <> 'object' then raise exception 'Something in the form isn''t right. Check it and try again.'; end if;
    v_oname := trim(coalesce(o->>'name', ''));
    if char_length(v_oname) = 0 then raise exception 'Give each % a name, like Small or 50ml.', lower(v_label); end if;
    if char_length(v_oname) > 30 then raise exception 'Shorten "%" to 30 letters or fewer.', left(v_oname, 30); end if;
    if lower(v_oname) = any(v_seen) then raise exception 'Two choices are called "%". Give each one its own name.', v_oname; end if;
    v_seen := v_seen || lower(v_oname);
    v_oprice := public.json_int(o->'price');
    if v_oprice is null or v_oprice < 1 then raise exception 'Enter a price for %.', v_oname; end if;
    if v_oprice > 100000000 then raise exception 'The price for % can be up to ₦100,000,000.', v_oname; end if;
    v_osale := public.json_int(o->'sale_price');
    if v_osale is not null and (v_osale < 1 or v_osale >= v_oprice) then
      raise exception 'The sale price for % must be less than its price (%).', v_oname, public.naira(v_oprice); end if;
    v_ostock := public.json_int(o->'stock');
    if v_ostock not between 0 and 1000000 then raise exception 'Enter how many % you have, from 0 to 1,000,000.', v_oname; end if;
    v_oid := case when o->>'id' ~ UUID_RE then (o->>'id')::uuid end;
    if v_oid is not null then
      update public.product_options set name = v_oname, price = v_oprice, sale_price = v_osale, stock = coalesce(v_ostock, stock), sort_order = i
      where id = v_oid and product_id = v.id;
      if not found then raise exception 'This product changed while you were editing it. Refresh the page and try again.'; end if;
    else
      if v_ostock is null then raise exception 'Enter how many % you have (0 is fine).', v_oname; end if;
      insert into public.product_options (product_id, shop_id, name, price, sale_price, stock, sort_order)
      values (v.id, v_shop, v_oname, v_oprice, v_osale, v_ostock, i);
    end if;
  end loop;
  return v.id;
end $$;

-- The shop answers a problem within 48 hours: refund (and how much was sent back), send it again, or explain (with photos if it helps).
-- "Send it again" puts the order back to packing: tick the items again, then hand it to a rider.
-- A late answer is still recorded, but the problem stays with you.
create or replace function public.answer_problem(p_order bigint, p_reply text, p_note text, p_refund int default null, p_photos text[] default '{}') returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); pr public.problems; late boolean; ph text; s public.shops; v_room int; v_auto boolean := false; v_cap int;
begin
  select * into pr from public.problems where order_id = v.id for update;
  if not found then raise exception 'There''s no problem on this order.'; end if;
  if pr.reply is not null or pr.status not in ('open', 'with_shopdesk') then raise exception 'You''ve already answered.'; end if;
  if p_reply is null or p_reply not in ('refund', 'resend', 'explain', 'return') then raise exception 'Choose how you''ll sort it.'; end if;
  if p_reply = 'explain' and char_length(trim(coalesce(p_note, ''))) < 10 then raise exception 'Say what happened.'; end if;
  -- asking for it back: only for a damaged or wrong item, and only while the shop still has 48 hours to answer
  if p_reply = 'return' and pr.kind not in ('damaged', 'wrong_item') then raise exception 'You can ask for it back only for a damaged or wrong item.'; end if;
  if p_reply = 'return' and (pr.status = 'with_shopdesk' or pr.created_at < now() - interval '48 hours') then raise exception 'It''s with ShopDesk now. Refund, send it again or explain.'; end if;
  if p_reply in ('refund', 'return') then
    v_room := public.order_refund_room(v.id);
    v_auto := v_room > 0;
    v_cap := greatest(v.amount_paid, 1);
    if v_auto then v_cap := v_room; end if;
    if p_refund is null or p_refund < 1 or p_refund > v_cap then
      if v_auto then raise exception 'Enter the amount to refund (up to %).', public.naira(v_room); end if;
      raise exception 'Enter the amount you sent back (up to %).', public.naira(v.amount_paid);
    end if;
  end if;
  if cardinality(coalesce(p_photos, '{}')) > 3 then raise exception 'Add up to 3 photos.'; end if;
  foreach ph in array coalesce(p_photos, '{}') loop
    if ph !~ ('^' || v.id || '/(v|pack)-[0-9a-f-]{36}\.jpg$') then raise exception 'A photo didn''t attach. Add it again.'; end if;
  end loop;
  late := pr.status = 'with_shopdesk' or pr.created_at < now() - interval '48 hours';
  update public.problems set reply = p_reply, reply_note = left(trim(coalesce(p_note, '')), 600), reply_photos = coalesce(p_photos, '{}'),
    refund_amount = case when p_reply in ('refund', 'return') then p_refund end, refund_auto = v_auto and p_reply = 'refund', answered_at = now(),
    status = case when late then 'with_shopdesk' else 'answered' end,
    escalated_at = case when late then coalesce(escalated_at, now()) else escalated_at end,
    escalated_by = case when late then coalesce(escalated_by, 'no_reply') else escalated_by end
  where id = pr.id;
  if v_auto and p_reply = 'refund' then perform public.refund_online(v.id, p_refund, 'the shop refunded a problem'); end if;
  if p_reply = 'resend' then
    update public.order_items set packed = false where order_id = v.id;
    update public.orders set status = 'paid', out_at = null, deliver_by = null, done_at = null, received_at = null, received_by = null where id = v.id;
  end if;
  select * into s from public.shops where id = v.shop_id;
  perform public.notify(v.customer_id, v.id, 'problem_answer', s.name, public.order_code(s.order_prefix, v.id) || ': '
    || case when p_reply = 'refund' and v_auto then 'refund of ' || public.naira(p_refund) || ' is going back to your card or account.'
            when p_reply = 'refund' then 'refund of ' || public.naira(p_refund) || ' sent. Confirm when it arrives.'
            when p_reply = 'resend' then 'sending it again.'
            when p_reply = 'return' then 'the shop wants it back by ' || public.lagos_time(now() + interval '3 days') || ', then refunds ' || public.naira(p_refund) || '. Keep it and its packaging ready.'
            else 'the shop answered.' end, '/o/' || v.public_token);
end $$;

-- The shop says it has sent the refund you ordered, with a photo of the transfer receipt. The customer confirms when it
-- arrives or says it didn't; if they do neither within 48 hours, it counts as received (see tidy()).
drop function if exists public.refund_sent(bigint);
create or replace function public.refund_sent(p_order bigint, p_receipt text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); pr public.problems; s public.shops;
begin
  select * into pr from public.problems where order_id = v.id and owed_amount is not null and owed_paid_at is null for update;
  if not found then raise exception 'No refund is owed on this order.'; end if;
  if p_receipt is null or p_receipt !~ ('^' || v.id || '/r-[0-9a-f-]{36}\.jpg$') then raise exception 'Add a photo of the transfer receipt.'; end if;
  -- if the customer said it didn't arrive, only they (or you) can close it; a new receipt goes to you
  update public.problems set owed_sent_at = now(), owed_receipt = p_receipt where id = pr.id;
  select * into s from public.shops where id = v.shop_id;
  if pr.owed_disputed_at is not null then
    perform public.notify_admins('admin_refund', 'New refund receipt · ' || public.order_code(s.order_prefix, v.id), s.name || ' · ' || public.naira(pr.owed_amount), '/admin#problems');
  end if;
  perform public.notify(v.customer_id, v.id, 'refund_sent', s.name, public.order_code(s.order_prefix, v.id) || ': refund of '
    || public.naira(pr.owed_amount) || ' sent. Check your bank and tell us if it arrived.', '/o/' || v.public_token);
end $$;

-- ---------- you, the admin ----------
create or replace function public.admin_overview() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return jsonb_build_object(
    'shops_total', (select count(*) from public.shops),
    'shops_new_7d', (select count(*) from public.shops where created_at > now() - interval '7 days'),
    'shops_active_7d', (select count(*) from public.shops where last_active_at > now() - interval '7 days'),
    'shops_suspended', (select count(*) from public.shops where status in ('suspended', 'banned')),
    'shops_pending', (select count(*) from public.shops where status = 'pending'),
    'applications', (select coalesce(jsonb_agg(x order by x->>'created_at'), '[]'::jsonb) from (
      select jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'status', s.status, 'owner_email', u.email, 'created_at', s.created_at,
        'sells', s.sells, 'location', s.location, 'social', s.social, 'whatsapp', s.whatsapp,
        'bank', s.bank, 'account_number', s.account_number, 'account_name', s.account_name,
        'products', (select count(*) from public.products p where p.shop_id = s.id and p.active),
        'photos', (select coalesce(jsonb_agg(q.photo_path), '[]'::jsonb) from (select photo_path from public.products p where p.shop_id = s.id and p.active order by p.created_at desc limit 6) q)) x
      from public.shops s left join auth.users u on u.id = s.owner_id where s.status = 'pending') t),
    'orders_today', (select count(*) from public.orders where created_at >= date_trunc('day', now())),
    'orders_7d', (select count(*) from public.orders where created_at > now() - interval '7 days'),
    'paid_value_7d', (select coalesce(sum(amount), 0) from public.payments where created_at > now() - interval '7 days'),
    'products_total', (select count(*) from public.products where active),
    'methods_30d', (select coalesce(jsonb_object_agg(method, n), '{}'::jsonb) from (select method, count(*) n from public.payments where created_at > now() - interval '30 days' group by method) m),
    'reports_open', (select count(*) from public.reports where resolved_at is null),
    'signups_14d', (select coalesce(jsonb_agg(jsonb_build_object('day', d::date, 'n', (select count(*) from public.shops s where s.created_at::date = d::date)) order by d), '[]'::jsonb)
                    from generate_series(date_trunc('day', now()) - interval '13 days', date_trunc('day', now()), interval '1 day') d),
    'shops', (select coalesce(jsonb_agg(x order by x->>'created_at' desc), '[]'::jsonb) from (
      select jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'status', s.status, 'owner_email', u.email, 'created_at', s.created_at, 'last_active_at', s.last_active_at,
        'whatsapp', s.whatsapp, 'sells', s.sells, 'location', s.location, 'review_note', s.review_note, 'details_changed_at', s.details_changed_at,
        'paid_until', s.paid_until, 'open', public.shop_open(s), 'products', (select count(*) from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin),
        'money_30d', (select coalesce(sum(amount), 0) from public.payments pm where pm.shop_id = s.id and pm.created_at > now() - interval '30 days'),
        'orders_7d', (select count(*) from public.orders o where o.shop_id = s.id and o.created_at > now() - interval '7 days'),
        'cancelled_30d', (select count(*) from public.orders o where o.shop_id = s.id and o.status = 'cancelled' and o.created_at > now() - interval '30 days'),
        'reports_open', (select count(*) from public.reports r where r.shop_id = s.id and r.resolved_at is null)) x
      from public.shops s left join auth.users u on u.id = s.owner_id) t));
end $$;

create or replace function public.admin_reports() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'shop', s.name, 'slug', s.slug, 'shop_id', s.id, 'reason', r.reason, 'contact', r.contact,
      'created_at', r.created_at, 'reporter', u.email, 'about', r.about, 'resolved_at', r.resolved_at, 'resolved_note', r.resolved_note,
      'message', (select jsonb_build_object('id', m.id, 'sender', m.sender, 'body', m.body, 'photo', m.photo, 'created_at', m.created_at) from public.messages m where m.id = r.message_id),
      'customer', case when r.about = 'customer' then (select jsonb_build_object('id', o.customer_id, 'name', o.customer_name, 'email', cu.email,
          'blocked', public.is_blocked(o.customer_id)) from public.orders o left join auth.users cu on cu.id = o.customer_id where o.id = r.order_id) end,
      'order', case when r.order_id is not null then public.admin_order_json(r.order_id) end,
      'their_orders', case when r.order_id is null and r.reporter_id is not null then
        (select coalesce(jsonb_agg(public.admin_order_json(o.id) order by o.created_at desc), '[]'::jsonb)
         from (select id, created_at from public.orders where shop_id = r.shop_id and customer_id = r.reporter_id order by created_at desc limit 5) o) end)
    order by r.created_at desc)
    from public.reports r join public.shops s on s.id = r.shop_id left join auth.users u on u.id = r.reporter_id
    where r.resolved_at is null or r.id in (select id from public.reports where resolved_at is not null order by resolved_at desc limit 50)), '[]'::jsonb);
end $$;

-- You read an order's chat without giving a reason when it has a problem with you (or one you decided), a report, or a
-- flagged message.
create or replace function public.admin_chat_free(v public.orders) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.problems p where p.order_id = v.id and public.problem_status(p) in ('with_shopdesk', 'decided'))
    or exists (select 1 from public.reports r where r.order_id = v.id) or exists (select 1 from public.messages m where m.order_id = v.id and m.flag is not null)
    or exists (select 1 from public.reports r where r.order_id is null and r.shop_id = v.shop_id and r.reporter_id = v.customer_id and r.resolved_at is null);
$$;

-- One order as you see it on Problems and Reports: what was ordered, the money, and when each step happened. No address or phone.
create or replace function public.admin_order_json(p_order bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', o.id, 'code', public.order_code(s.order_prefix, o.id), 'status', o.status, 'mode', o.mode, 'customer_name', o.customer_name,
    'items_total', o.items_total, 'delivery_fee', o.delivery_fee, 'delivery_paid_by', o.delivery_paid_by, 'amount_paid', o.amount_paid,
    'created_at', o.created_at, 'confirmed_at', o.confirmed_at, 'customer_says_paid_at', o.customer_says_paid_at, 'paid_at', o.paid_at, 'out_at', o.out_at,
    'deliver_by', o.deliver_by, 'done_at', o.done_at, 'received_by', o.received_by, 'rider_name', o.rider_name, 'packing_photo', o.packing_photo,
    'cancel_reason', o.cancel_reason, 'cancel_text', case when o.status = 'cancelled' then public.cancel_text(o.cancel_reason) end, 'cancel_note', o.cancel_note,
    'chat_free', public.admin_chat_free(o),
    'items', (select jsonb_agg(jsonb_build_object('name', i.name, 'qty', i.qty, 'price', i.price, 'packed', i.packed, 'photo', i.photo_path) order by i.id) from public.order_items i where i.order_id = o.id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('amount', pay.amount, 'method', pay.method, 'at', pay.created_at) order by pay.created_at), '[]'::jsonb)
      from public.payments pay where pay.order_id = o.id),
    'messages', (select count(*) from public.messages m where m.order_id = o.id),
    'problem', (select public.problem_status(p) from public.problems p where p.order_id = o.id))
  from public.orders o join public.shops s on s.id = o.shop_id where o.id = p_order;
$$;

-- An order's chat for you. Any other chat than the ones above opens only with a reason you write.
-- Every look, and its reason, goes in the audit log.
drop function if exists public.admin_order_chat(bigint);
create or replace function public.admin_order_chat(p_order bigint, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders; s public.shops; free boolean;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into v from public.orders where id = p_order;
  if not found then raise exception 'Order not found.'; end if;
  free := public.admin_chat_free(v);
  if not free and char_length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Write why you''re reading this chat (it goes in the log).'; end if;
  select * into s from public.shops where id = v.shop_id;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'chat_view', v.shop_id,
    left('Order ' || public.order_code(s.order_prefix, v.id) || case when free then '' else '. Reason: ' || trim(p_reason) end, 300));
  return jsonb_build_object('shop', s.name, 'customer', v.customer_name, 'code', public.order_code(s.order_prefix, v.id),
    'messages', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'sender', m.sender, 'body', m.body, 'photo', m.photo, 'flag', m.flag, 'created_at', m.created_at) order by m.id), '[]'::jsonb)
      from public.messages m where m.order_id = v.id));
end $$;

create or replace function public.admin_resolve_report(p_report bigint, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare v_shop uuid;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  update public.reports set resolved_at = now(), resolved_note = left(coalesce(p_note, ''), 300) where id = p_report returning shop_id into v_shop;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'resolve_report', v_shop, 'report ' || p_report || ': ' || left(coalesce(p_note, ''), 300));
end $$;

create or replace function public.admin_set_shop_status(p_shop uuid, p_status text, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare v public.shops;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  if p_status not in ('active', 'suspended', 'banned') then raise exception 'Unknown status.'; end if;
  if char_length(trim(coalesce(p_note, ''))) < 5 then raise exception 'Write the reason (it goes in the audit log).'; end if;
  select * into v from public.shops where id = p_shop;
  update public.shops set status = p_status where id = p_shop;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'set_status:' || p_status, p_shop, left(p_note, 300));
  if v.id is not null and v.status is distinct from p_status then
    perform public.shopdesk_says(v.id, case p_status
      when 'active' then 'Your shop is open again. Customers can order from you now.'
      when 'suspended' then 'Your shop page is closed for now. Reply here and we''ll sort it out together.'
      else 'Your shop is closed by ShopDesk. Reply here if you think this is a mistake.' end);
  end if;
end $$;

-- Delete a shop for good. Its products, orders, order items, payments, reports and plan payments leave the app
-- (the database removes them together), but a private copy goes to Records first (see shops_archive), and all its
-- photos are kept (products, packing, problems, refund receipts, chat). You must type the shop's link name and a reason;
-- the audit log keeps a note of what was deleted.
-- To stop a vendor without losing their history, use "Close for good" (status banned) instead.
create or replace function public.admin_delete_shop(p_shop uuid, p_confirm_slug text, p_note text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.shops; v_email text; v_orders int; v_products int; v_photos jsonb;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into v from public.shops where id = p_shop for update;
  if not found then raise exception 'Shop not found.'; end if;
  if lower(trim(coalesce(p_confirm_slug, ''))) <> v.slug then raise exception 'Type the shop''s link name exactly to confirm.'; end if;
  if char_length(trim(coalesce(p_note, ''))) < 5 then raise exception 'Write the reason (it goes in the audit log).'; end if;
  select email into v_email from auth.users where id = v.owner_id;
  select count(*) into v_orders from public.orders where shop_id = v.id;
  select count(*), coalesce(jsonb_agg(photo_path) filter (where coalesce(photo_path, '') <> ''), '[]'::jsonb)
    into v_products, v_photos from public.products where shop_id = v.id;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'delete_shop', v.id,
    left(format('Deleted %s (/%s, %s). Reason: %s. Removed %s orders and %s products.', v.name, v.slug, coalesce(v_email, 'no email'), trim(p_note), v_orders, v_products), 300));
  perform set_config('shopdesk.delete_reason', left(trim(p_note), 300), true);
  delete from public.shops where id = v.id;
  perform set_config('shopdesk.delete_reason', '', true);
  return jsonb_build_object('photos', v_photos, 'orders', v_orders, 'products', v_products);
end $$;

-- Vetting: approve or reject a shop that's waiting. Rejecting needs a reason. Both go in the audit log, and the shop hears
-- it in its ShopDesk chat. Suspending, closing or reopening a shop also tells the shop there (your reason stays private).
create or replace function public.admin_review_shop(p_shop uuid, p_approve boolean, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v public.shops; v_note text := left(trim(coalesce(p_note, '')), 300);
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into v from public.shops where id = p_shop for update;
  if not found then raise exception 'Shop not found.'; end if;
  if v.status not in ('pending', 'rejected') then raise exception 'This shop is not waiting for approval.'; end if;
  if not p_approve and char_length(v_note) < 5 then raise exception 'Write why the shop is not approved (the vendor sees it).'; end if;
  -- a shop opens only once the owner's ID is checked
  if p_approve and v.verify_status <> 'verified' then raise exception 'Check their ID first.'; end if;
  update public.shops set status = case when p_approve then 'active' else 'rejected' end, reviewed_at = now(), review_note = v_note,
    paid_until = case when p_approve then coalesce(paid_until, now() + make_interval(days => (select trial_days from public.settings where id = 1))) else paid_until end
  where id = p_shop;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), case when p_approve then 'approve' else 'reject' end, p_shop, coalesce(nullif(v_note, ''), case when p_approve then 'approved' else '' end));
  perform public.shopdesk_says(v.id, case when p_approve
    then 'Good news: ' || v.name || ' is approved and open for orders. Your link: https://shopdesk.com.ng/' || v.slug || E'\nShare it on your WhatsApp status, in your chats and in your Instagram bio.'
    else 'We can''t open ' || v.name || ' yet: ' || v_note || E'\nFix it in the Shop tab, then reply here and we''ll check again.' end);
end $$;

-- Support view: a shop's recent orders WITH customer details and what each ordered, only with a written reason, and always logged.
create or replace function public.admin_support_view(p_shop uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  if char_length(trim(coalesce(p_reason, ''))) < 10 then raise exception 'Write why you need to see this shop''s orders (at least a sentence).'; end if;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'support_view', p_shop, left(p_reason, 300));
  return coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'created_at', o.created_at, 'status', o.status, 'customer_name', o.customer_name, 'customer_phone', o.customer_phone,
      'address', o.address, 'items_total', o.items_total, 'delivery_fee', o.delivery_fee, 'amount_paid', o.amount_paid,
      'items', (select coalesce(string_agg(i.qty || ' × ' || i.name, ', ' order by i.id), '') from public.order_items i where i.order_id = o.id)) order by o.created_at desc)
    from (select * from public.orders where shop_id = p_shop order by created_at desc limit 50) o), '[]'::jsonb);
end $$;

create or replace function public.admin_audit_log() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('at', a.created_at, 'who', u.email, 'action', a.action, 'shop', s.name, 'detail', a.detail) order by a.created_at desc)
    from (select * from public.audit_log order by created_at desc limit 100) a left join auth.users u on u.id = a.actor left join public.shops s on s.id = a.shop_id), '[]'::jsonb);
end $$;

-- Needs attention: warning signs across all shops, most serious first. No customer details.
create or replace function public.admin_attention() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare st public.settings;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into st from public.settings where id = 1;
  return coalesce((select jsonb_agg(x order by (x->>'level')::int, x->>'since') from (
    select jsonb_build_object('kind', 'says_paid', 'level', 1, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(o.customer_says_paid_at),
      'text', count(*) || case when count(*) = 1 then ' order: the customer says they paid' else ' orders: customers say they paid' end || ', and the shop hasn''t confirmed it for over a day') as x
    from public.orders o join public.shops s on s.id = o.shop_id
    where o.customer_says_paid and o.status in ('awaiting', 'part') and o.customer_says_paid_at < now() - interval '1 day' group by s.id
    union all
    select jsonb_build_object('kind', 'not_sent', 'level', 1, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(o.paid_at),
      'text', count(*) || case when count(*) = 1 then ' paid order hasn''t' else ' paid orders haven''t' end || ' been sent after 5 days')
    from public.orders o join public.shops s on s.id = o.shop_id where o.status = 'paid' and o.paid_at < now() - interval '5 days' group by s.id
    union all
    select jsonb_build_object('kind', 'not_delivered', 'level', 2, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(o.paid_at),
      'text', count(*) || case when count(*) = 1 then ' order is' else ' orders are' end || ' marked on its way but not delivered a week after payment')
    from public.orders o join public.shops s on s.id = o.shop_id where o.status = 'out' and o.paid_at < now() - interval '7 days' group by s.id
    union all
    select jsonb_build_object('kind', 'late', 'level', 1, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(o.deliver_by),
      'text', count(*) || case when count(*) = 1 then ' order is' else ' orders are' end || ' past the delivery time the shop promised')
    from public.orders o join public.shops s on s.id = o.shop_id where o.status = 'out' and o.deliver_by < now() - interval '2 hours' group by s.id
    union all
    select jsonb_build_object('kind', 'bank_changed', 'level', 1, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', s.details_changed_at,
      'text', 'Bank details changed after approval. Check the new account name fits the business.')
    from public.shops s where s.details_changed_at > now() - interval '14 days'
    union all
    select jsonb_build_object('kind', 'reports', 'level', 1, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(r.created_at),
      'text', count(*) || case when count(*) = 1 then ' open report from a customer' else ' open reports from customers' end)
    from public.reports r join public.shops s on s.id = r.shop_id where r.resolved_at is null group by s.id
    union all
    select jsonb_build_object('kind', 'cancellations', 'level', 2, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(o.created_at),
      'text', count(*) || ' cancelled orders in the last 30 days')
    from public.orders o join public.shops s on s.id = o.shop_id where o.status = 'cancelled' and o.created_at > now() - interval '30 days' group by s.id having count(*) >= 5
    union all
    select jsonb_build_object('kind', 'quiet', 'level', 3, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', s.last_active_at,
      'text', 'Hasn''t opened ShopDesk in ' || extract(day from now() - s.last_active_at)::int || ' days'
        || case when not exists (select 1 from public.products p where p.shop_id = s.id and p.active) then ', and has no products' else '' end)
    from public.shops s where s.status = 'active' and s.last_active_at < now() - interval '7 days'
    union all
    select jsonb_build_object('kind', 'waiting', 'level', 2, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', s.created_at,
      'text', 'Waiting for approval for ' || extract(day from now() - s.created_at)::int || ' days')
    from public.shops s where s.status = 'pending' and s.created_at < now() - interval '2 days'
    union all
    select jsonb_build_object('kind', 'problems', 'level', 1, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(p.created_at),
      'text', count(*) || case when count(*) = 1 then ' problem is' else ' problems are' end || ' waiting for your decision (see Problems)')
    from public.problems p join public.shops s on s.id = p.shop_id where public.problem_status(p) = 'with_shopdesk' group by s.id
    union all
    select jsonb_build_object('kind', 'upheld', 'level', 1, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(p.decided_at),
      'text', count(*) || ' complaints decided against this shop in the last 30 days. Think about suspending it.')
    from public.problems p join public.shops s on s.id = p.shop_id where p.decision = 'customer' and p.decided_at > now() - interval '30 days' group by s.id having count(*) >= 3
    union all
    select jsonb_build_object('kind', 'refund_overdue', 'level', 1, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(p.owed_by),
      'text', 'Owes ' || public.naira(sum(p.owed_amount)::int) || ' in refunds past the deadline. Its page is paused.')
    from public.problems p join public.shops s on s.id = p.shop_id where p.owed_amount is not null and p.owed_paid_at is null and p.owed_by < now() group by s.id
    union all
    select jsonb_build_object('kind', 'refund_disputed', 'level', 1, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(p.owed_disputed_at),
      'text', count(*) || case when count(*) = 1 then ' customer says' else ' customers say' end || ' a refund didn''t arrive. Check the receipt in Problems.')
    from public.problems p join public.shops s on s.id = p.shop_id where p.owed_disputed_at is not null and p.owed_paid_at is null group by s.id
    union all
    select jsonb_build_object('kind', 'other_account', 'level', 1, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(m.created_at),
      'text', 'Sent a different account number to ' || count(distinct m.order_id) || case when count(distinct m.order_id) = 1 then ' customer' else ' customers' end || ' in chat. Possible scam.')
    from public.messages m join public.shops s on s.id = m.shop_id where m.flag = 'other_account' and m.created_at > now() - interval '30 days' group by s.id
    union all
    select jsonb_build_object('kind', 'chat_reports', 'level', 2, 'shop_id', s.id, 'shop', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'since', min(r.created_at),
      'text', count(*) || ' messages from this shop reported in 30 days')
    from public.reports r join public.shops s on s.id = r.shop_id where r.message_id is not null and r.about = 'shop' and r.created_at > now() - interval '30 days'
    group by s.id having count(*) >= 2
  ) t), '[]'::jsonb);
end $$;

-- Problems: open ones first (waiting for you, then waiting for the shop, then for the customer), and closed ones from the last 30 days.
-- The customer's email and phone show only once a problem is with you, so you can contact them to sort it out.
create or replace function public.admin_problems() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(x order by (x->>'rank')::int, x->>'created_at') from (
    select jsonb_build_object('id', p.id, 'rank', case e.st when 'with_shopdesk' then 0 when 'open' then 1 when 'answered' then 2 else 3 end,
      'status', e.st, 'escalated_by', coalesce(p.escalated_by, case when e.st = 'with_shopdesk' and p.status = 'open' then 'no_reply' end),
      'kind', p.kind, 'details', p.details, 'photos', to_jsonb(p.photos), 'reply', p.reply, 'reply_note', p.reply_note, 'reply_photos', to_jsonb(p.reply_photos),
      'refund_amount', p.refund_amount, 'refund_received_at', p.refund_received_at, 'created_at', p.created_at, 'reply_by', p.created_at + interval '48 hours',
      'answered_at', p.answered_at, 'escalated_at', p.escalated_at, 'decide_by', public.problem_decide_by(p), 'decision', p.decision, 'decision_note', p.decision_note, 'decided_at', p.decided_at, 'closed_at', p.closed_at,
      'owed_amount', p.owed_amount, 'owed_by', p.owed_by, 'owed_sent_at', p.owed_sent_at, 'owed_paid_at', p.owed_paid_at, 'owed_cleared_by', p.owed_cleared_by,
      'owed_receipt', p.owed_receipt, 'owed_disputed_at', p.owed_disputed_at,
      'order', public.admin_order_json(o.id),
      'shop', jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'status', s.status,
        'upheld_30d', (select count(*) from public.problems q where q.shop_id = s.id and q.decision = 'customer' and q.decided_at > now() - interval '30 days')),
      'customer', jsonb_build_object('name', o.customer_name,
        'email', case when e.st in ('with_shopdesk', 'decided') then u.email end, 'phone', case when e.st in ('with_shopdesk', 'decided') then o.customer_phone end,
        'id', p.customer_id, 'blocked', public.is_blocked(p.customer_id),
        'rejected_90d', (select count(*) from public.problems q where q.customer_id = p.customer_id and q.decision = 'shop' and q.decided_at > now() - interval '90 days'))) as x
    from public.problems p join public.orders o on o.id = p.order_id join public.shops s on s.id = p.shop_id
      left join auth.users u on u.id = p.customer_id cross join lateral (select public.problem_status(p) as st) e
    where p.closed_at is null or p.closed_at > now() - interval '30 days' or (p.owed_amount is not null and p.owed_paid_at is null)
  ) t), '[]'::jsonb);
end $$;

-- You decide a problem: the customer was right or the shop was right. Both see your decision. If the customer was right you can
-- set a refund: the shop has 48 hours to pay it, or its page stops taking orders until the customer confirms it.
drop function if exists public.admin_decide_problem(bigint, text, text);
create or replace function public.admin_decide_problem(p_problem bigint, p_decision text, p_note text, p_owed int default null) returns void
language plpgsql security definer set search_path = public as $$
declare pr public.problems; v public.orders; s public.shops; c text; cap int; due timestamptz := now() + interval '48 hours'; v_room int; v_auto boolean;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into pr from public.problems where id = p_problem for update;
  if not found then raise exception 'Problem not found.'; end if;
  if pr.status in ('sorted', 'decided') then raise exception 'This problem is already closed.'; end if;
  if p_decision is null or p_decision not in ('customer', 'shop') then raise exception 'Choose who was right.'; end if;
  if char_length(trim(coalesce(p_note, ''))) < 5 then raise exception 'Write your decision.'; end if;
  select * into v from public.orders where id = pr.order_id;
  select * into s from public.shops where id = pr.shop_id;
  v_room := public.order_refund_room(v.id);
  v_auto := p_owed is not null and v_room > 0;
  cap := case when v_auto then v_room else greatest(v.amount_paid, v.items_total + case when v.delivery_paid_by = 'customer' then coalesce(v.delivery_fee, 0) else 0 end) end;
  if p_owed is not null and (p_decision <> 'customer' or p_owed < 1 or p_owed > cap) then
    raise exception 'The refund must be between ₦1 and %.', public.naira(cap); end if;
  update public.problems set status = 'decided', decision = p_decision, decision_note = left(trim(p_note), 600), decided_at = now(), closed_at = now(),
    escalated_at = coalesce(escalated_at, now()), owed_amount = p_owed, owed_by = case when p_owed is not null then due end,
    owed_sent_at = case when v_auto then now() end, owed_paid_at = case when v_auto then now() end,
    owed_cleared_by = case when v_auto then 'shopdesk' end, refund_auto = refund_auto or coalesce(v_auto, false)
  where id = pr.id;
  if v_auto then perform public.refund_online(v.id, p_owed, 'ShopDesk decided the customer was right'); end if;
  c := public.order_code(s.order_prefix, pr.order_id);
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'problem_decided', pr.shop_id,
    left('Order ' || c || ': ' || case when p_decision = 'customer' then 'the customer was right. ' else 'the shop was right. ' end
      || case when p_owed is not null then 'Refund ' || public.naira(p_owed) || case when v_auto then ' (sent by ShopDesk). ' else '. ' end else '' end || trim(p_note), 300));
  insert into public.messages (order_id, shop_id, customer_id, sender, body) values (v.id, v.shop_id, v.customer_id, 'shopdesk', left(
    'ShopDesk decided: ' || case when p_decision = 'shop' then 'the shop was right.'
      else 'the customer was right.' || case when v_auto then ' ' || public.naira(p_owed) || ' is going back to the customer now.'
        when p_owed is not null then ' ' || s.name || ' refunds ' || public.naira(p_owed) || ' by ' || public.lagos_time(due) || '.' else '' end end
    || E'\n' || trim(p_note), 1000));
  perform public.notify(v.customer_id, v.id, 'decided', 'ShopDesk decided · ' || c,
    case when p_decision = 'shop' then 'The shop was right.'
         when v_auto then 'You were right. ' || public.naira(p_owed) || ' is going back to your card or account.'
         when p_owed is not null then 'You were right. ' || s.name || ' must refund ' || public.naira(p_owed) || ' by ' || public.lagos_time(due) || '.'
         else 'You were right.' end, '/o/' || v.public_token);
  perform public.notify(s.owner_id, v.id, 'decided', 'ShopDesk decided · ' || c,
    case when p_decision = 'shop' then 'You were right.'
         when v_auto then 'ShopDesk refunded the customer ' || public.naira(p_owed) || '. It comes off your next online sales.'
         when p_owed is not null then 'Refund ' || public.naira(p_owed) || ' by ' || public.lagos_time(due) || ' or your page pauses.'
         else 'The customer was right.' end, '/?order=' || v.id || '#orders');
  -- strict on both sides: a complaint decided against the shop is a flag; a customer with 3 complaints decided against
  -- them in 90 days is blocked
  if p_decision = 'customer' then
    perform public.add_shop_flag(s.id, pr.id, public.kind_text(pr.kind) || ' · ' || c);
  elsif pr.customer_id is not null and not public.is_blocked(pr.customer_id)
    and (select count(*) from public.problems where customer_id = pr.customer_id and decision = 'shop' and decided_at > now() - interval '90 days') >= 3 then
    insert into public.blocked_users (user_id, reason, created_by) values (pr.customer_id, '3 complaints decided against them in 90 days', null)
    on conflict (user_id) do nothing;
    insert into public.audit_log (actor, action, detail) values (null, 'block_customer',
      left(coalesce((select email from auth.users where id = pr.customer_id), 'customer') || ': 3 complaints decided against them in 90 days (automatic)', 300));
  end if;
end $$;

-- While a problem is with ShopDesk, you can write in that order's chat. Both the shop and the customer see it as
-- "ShopDesk" and hear about it. Once you decide, you can't write there any more.
create or replace function public.admin_case_message(p_problem bigint, p_body text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pr public.problems; v public.orders; s public.shops; m public.messages; b text := left(trim(coalesce(p_body, '')), 1000); c text;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into pr from public.problems where id = p_problem;
  if not found then raise exception 'Problem not found.'; end if;
  if public.problem_status(pr) <> 'with_shopdesk' then raise exception 'You can write in the chat only while the problem is with you.'; end if;
  if b = '' then raise exception 'Write a message.'; end if;
  select * into v from public.orders where id = pr.order_id;
  select * into s from public.shops where id = v.shop_id;
  insert into public.messages (order_id, shop_id, customer_id, sender, body) values (v.id, v.shop_id, v.customer_id, 'shopdesk', b) returning * into m;
  c := public.order_code(s.order_prefix, v.id);
  perform public.notify(v.customer_id, v.id, 'message', 'ShopDesk · ' || c, b, '/o/' || v.public_token || '#chat');
  perform public.notify(s.owner_id, v.id, 'message', 'ShopDesk · ' || c, b, '/?chat=' || v.id || '#orders');
  return jsonb_build_object('id', m.id, 'sender', m.sender, 'body', m.body, 'photo', m.photo, 'flag', m.flag, 'created_at', m.created_at);
end $$;

-- Admin > Customers: find a customer by name, email or phone, with their orders, problems and reports, to block them.
-- Shop owners who also buy from other shops show here too, with their shop's name.
create or replace function public.admin_find_customers(p_q text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare q text := lower(trim(coalesce(p_q, ''))); d text := regexp_replace(coalesce(p_q, ''), '\D', '', 'g');
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  if char_length(q) < 2 then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(x order by x->>'last_order' desc nulls last) from (
    select jsonb_build_object('id', u.id, 'email', u.email,
        'name', coalesce(nullif(c.name, ''), (select o.customer_name from public.orders o where o.customer_id = u.id order by o.created_at desc limit 1), ''),
        'phone', coalesce(nullif(c.phone, ''), (select o.customer_phone from public.orders o where o.customer_id = u.id order by o.created_at desc limit 1), ''),
        'orders', (select count(*) from public.orders o where o.customer_id = u.id),
        'problems', (select count(*) from public.problems p where p.customer_id = u.id),
        'lost', (select count(*) from public.problems p where p.customer_id = u.id and p.decision = 'shop'),
        'reported', (select count(*) from public.reports r join public.messages m on m.id = r.message_id where r.about = 'customer' and m.customer_id = u.id),
        'last_order', (select max(o.created_at) from public.orders o where o.customer_id = u.id),
        'blocked', public.is_blocked(u.id), 'block_reason', (select b.reason from public.blocked_users b where b.user_id = u.id),
        'shop', (select sh.name from public.shops sh where sh.owner_id = u.id)) x
    from auth.users u left join public.customers c on c.user_id = u.id
    where (not public.has_shop(u.id) or public.has_shopped(u.id)) and not exists (select 1 from public.admins a where a.user_id = u.id)
      and (lower(coalesce(u.email, '')) like '%' || q || '%' or lower(coalesce(c.name, '')) like '%' || q || '%'
        or (char_length(d) >= 4 and regexp_replace(coalesce(c.phone, ''), '\D', '', 'g') like '%' || d || '%')
        or exists (select 1 from public.orders o where o.customer_id = u.id
                   and (lower(o.customer_name) like '%' || q || '%' or (char_length(d) >= 4 and regexp_replace(coalesce(o.customer_phone, ''), '\D', '', 'g') like '%' || d || '%'))))
    limit 30) z), '[]'::jsonb);
end $$;

revoke all on function public.admin_case_message(bigint, text), public.admin_find_customers(text) from public, anon;
grant execute on function public.admin_case_message(bigint, text), public.admin_find_customers(text) to authenticated;

-- Block a customer who abuses ShopDesk (insults, fake problems, unpaid orders). They can't order, write or report.
-- For a shop owner this only stops their buying: their own shop keeps running (suspend the shop for that).
create or replace function public.admin_block_user(p_user uuid, p_block boolean, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  if char_length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Write the reason (it goes in the audit log).'; end if;
  if p_user is null or (public.has_shop(p_user) and not public.has_shopped(p_user)) then raise exception 'That isn''t a customer account. Suspend the shop instead.'; end if;
  if p_block then
    insert into public.blocked_users (user_id, reason, created_by) values (p_user, left(trim(p_reason), 300), auth.uid())
    on conflict (user_id) do update set reason = excluded.reason, created_by = excluded.created_by, created_at = now();
  else
    delete from public.blocked_users where user_id = p_user;
  end if;
  insert into public.audit_log (actor, action, detail) values (auth.uid(), case when p_block then 'block_customer' else 'unblock_customer' end,
    left((select email from auth.users where id = p_user) || ': ' || trim(p_reason), 300));
end $$;

-- You clear a refund yourself (for example the customer got it but didn't confirm). The shop's page takes orders again.
create or replace function public.admin_clear_owed(p_problem bigint, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare pr public.problems; s public.shops; v public.orders; c text;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  if char_length(trim(coalesce(p_note, ''))) < 5 then raise exception 'Write why (it goes in the audit log).'; end if;
  update public.problems set owed_paid_at = now(), owed_cleared_by = 'admin' where id = p_problem and owed_amount is not null and owed_paid_at is null returning * into pr;
  if not found then raise exception 'No refund is owed on this problem.'; end if;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'refund_cleared', pr.shop_id, left('Problem ' || pr.id || ': ' || trim(p_note), 300));
  -- both sides hear the decision
  select * into s from public.shops where id = pr.shop_id;
  select * into v from public.orders where id = pr.order_id;
  c := public.order_code(s.order_prefix, v.id);
  perform public.notify(s.owner_id, v.id, 'refund_ok', 'Refund cleared · ' || c, 'ShopDesk closed the refund.', '/?order=' || v.id || '#orders');
  perform public.notify(v.customer_id, v.id, 'refund_ok', s.name, c || ': ShopDesk checked the refund and closed it.', '/o/' || v.public_token);
end $$;

-- Growth: the last 12 weeks across all shops, top shops, and approved shops that never got an order (to follow up).
create or replace function public.admin_growth() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return jsonb_build_object(
    'weeks', (select jsonb_agg(jsonb_build_object('week', w::date,
        'orders', (select count(*) from public.orders o where o.created_at >= w and o.created_at < w + interval '1 week' and o.status <> 'cancelled'),
        'money', (select coalesce(sum(amount), 0) from public.payments p where p.created_at >= w and p.created_at < w + interval '1 week'),
        'new_shops', (select count(*) from public.shops s where s.created_at >= w and s.created_at < w + interval '1 week')) order by w)
      from generate_series(date_trunc('week', now()) - interval '11 weeks', date_trunc('week', now()), interval '1 week') w),
    'top_shops', (select coalesce(jsonb_agg(x order by (x->>'money')::bigint desc), '[]'::jsonb) from (
      select jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'money', sum(p.amount), 'orders', count(distinct p.order_id)) x
      from public.payments p join public.shops s on s.id = p.shop_id where p.created_at > now() - interval '30 days' group by s.id order by sum(p.amount) desc limit 5) t),
    'no_orders', (select coalesce(jsonb_agg(x order by x->>'approved_at'), '[]'::jsonb) from (
      select jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'whatsapp', s.whatsapp, 'approved_at', s.reviewed_at,
        'products', (select count(*) from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin)) x
      from public.shops s where s.status = 'active' and coalesce(s.reviewed_at, s.created_at) < now() - interval '7 days'
        and not exists (select 1 from public.orders o where o.shop_id = s.id)) t));
end $$;

-- One shop on one page: details, products, orders and money by week, reports, plan payments and its history. No customer details.
create or replace function public.admin_shop_detail(p_shop uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s public.shops;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into s from public.shops where id = p_shop;
  if not found then raise exception 'Shop not found.'; end if;
  return jsonb_build_object(
    'shop', jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'status', s.status, 'open', public.shop_open(s), 'owner_email', (select email from auth.users where id = s.owner_id),
      'sells', s.sells, 'location', s.location, 'social', s.social, 'whatsapp', s.whatsapp, 'bank', s.bank, 'account_number', s.account_number, 'account_name', s.account_name,
      'allow_part_payment', s.allow_part_payment, 'delivery_paid_by', s.delivery_paid_by, 'created_at', s.created_at, 'reviewed_at', s.reviewed_at, 'review_note', s.review_note,
      'last_active_at', s.last_active_at, 'paid_until', s.paid_until, 'details_changed_at', s.details_changed_at, 'pay_test', s.pay_test),
    'totals', (select jsonb_build_object('orders', count(*), 'delivered', count(*) filter (where status = 'delivered'), 'cancelled', count(*) filter (where status = 'cancelled'),
        'open_orders', count(*) filter (where status in ('awaiting', 'part', 'paid', 'out')),
        'paid_open', count(*) filter (where status in ('part', 'paid', 'out')), 'money', (select coalesce(sum(amount), 0) from public.payments where shop_id = s.id))
      from public.orders where shop_id = s.id),
    'weeks', (select jsonb_agg(jsonb_build_object('week', w::date,
        'orders', (select count(*) from public.orders o where o.shop_id = s.id and o.created_at >= w and o.created_at < w + interval '1 week' and o.status <> 'cancelled'),
        'money', (select coalesce(sum(amount), 0) from public.payments p where p.shop_id = s.id and p.created_at >= w and p.created_at < w + interval '1 week')) order by w)
      from generate_series(date_trunc('week', now()) - interval '11 weeks', date_trunc('week', now()), interval '1 week') w),
    'products', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'price', p.price, 'sale_price', p.sale_price, 'stock', p.stock, 'active', p.active,
        'hidden_by_admin', p.hidden_by_admin, 'hidden_reason', p.hidden_reason, 'photo_path', p.photo_path, 'created_at', p.created_at, 'option_label', p.option_label,
        'description', p.description,
        'options', (select coalesce(jsonb_agg(jsonb_build_object('name', o.name, 'price', o.price, 'sale_price', o.sale_price, 'stock', o.stock) order by o.sort_order), '[]'::jsonb)
          from public.product_options o where o.product_id = p.id)) order by p.created_at desc), '[]'::jsonb) from public.products p where p.shop_id = s.id),
    'reports', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'reason', r.reason, 'contact', r.contact, 'created_at', r.created_at, 'resolved_at', r.resolved_at, 'resolved_note', r.resolved_note)
        order by r.created_at desc), '[]'::jsonb) from public.reports r where r.shop_id = s.id),
    'plan_payments', (select coalesce(jsonb_agg(jsonb_build_object('amount', pp.amount, 'months', pp.months, 'note', pp.note, 'paid_until', pp.paid_until, 'created_at', pp.created_at)
        order by pp.created_at desc), '[]'::jsonb) from public.plan_payments pp where pp.shop_id = s.id),
    'log', (select coalesce(jsonb_agg(jsonb_build_object('at', a.created_at, 'who', u.email, 'action', a.action, 'detail', a.detail) order by a.created_at desc), '[]'::jsonb)
      from (select * from public.audit_log where shop_id = s.id order by created_at desc limit 50) a left join auth.users u on u.id = a.actor));
end $$;

-- Hide a product that breaks the rules (the vendor sees why and can't show it again), or show it again.
create or replace function public.admin_hide_product(p_product uuid, p_hide boolean, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v public.products; v_reason text := left(trim(coalesce(p_reason, '')), 200);
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  if p_hide and char_length(v_reason) < 5 then raise exception 'Write why it''s hidden (the vendor sees it).'; end if;
  update public.products set hidden_by_admin = p_hide, hidden_reason = case when p_hide then v_reason else '' end where id = p_product returning * into v;
  if not found then raise exception 'Product not found.'; end if;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), case when p_hide then 'hide_product' else 'show_product' end, v.shop_id, left(v.name || case when p_hide then ': ' || v_reason else '' end, 300));
end $$;

create or replace function public.admin_save_settings(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  update public.settings set
    monthly_price = coalesce((p->>'monthly_price')::int, monthly_price), trial_days = coalesce((p->>'trial_days')::int, trial_days),
    grace_days = coalesce((p->>'grace_days')::int, grace_days), close_unpaid = coalesce((p->>'close_unpaid')::boolean, close_unpaid),
    pay_bank = left(trim(coalesce(p->>'pay_bank', pay_bank)), 30), pay_account_number = left(regexp_replace(coalesce(p->>'pay_account_number', pay_account_number), '\s', '', 'g'), 20),
    pay_account_name = left(trim(coalesce(p->>'pay_account_name', pay_account_name)), 60), admin_whatsapp = left(trim(coalesce(p->>'admin_whatsapp', admin_whatsapp)), 20),
    invites_on = coalesce((p->>'invites_on')::boolean, invites_on), invite_months = coalesce((p->>'invite_months')::int, invite_months),
    invited_months = coalesce((p->>'invited_months')::int, invited_months),
    online_pay_on = coalesce((p->>'online_pay_on')::boolean, online_pay_on), delivery_on = coalesce((p->>'delivery_on')::boolean, delivery_on),
    delivery_margin = coalesce((p->>'delivery_margin')::int, delivery_margin), paystack_fee_by = coalesce(p->>'paystack_fee_by', paystack_fee_by),
    online_service_fee = coalesce((p->>'online_service_fee')::int, online_service_fee),
    pay_gateways = coalesce((select array_agg(distinct g) from jsonb_array_elements_text(p->'pay_gateways') g), pay_gateways),
    free_orders = coalesce((p->>'free_orders')::int, free_orders),
    updated_at = now()
  where id = 1;
  if (select delivery_on and not online_pay_on from public.settings where id = 1) then
    raise exception 'ShopDesk Delivery is paid online, so Pay online has to be on while it''s on.'; end if;
  insert into public.audit_log (actor, action, detail) values (auth.uid(), 'settings', left(p::text, 300));
end $$;

-- Announcements: a notice shown in every vendor's app until it ends.
create or replace function public.admin_post_announcement(p_title text, p_body text, p_days int default 7) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  if char_length(trim(coalesce(p_title, ''))) < 3 then raise exception 'Give the notice a short title.'; end if;
  insert into public.announcements (title, body, ends_at, created_by)
  values (left(trim(p_title), 80), left(trim(coalesce(p_body, '')), 600), case when coalesce(p_days, 0) > 0 then now() + make_interval(days => least(p_days, 365)) end, auth.uid());
  insert into public.audit_log (actor, action, detail) values (auth.uid(), 'announce', left(trim(p_title), 300));
end $$;

create or replace function public.admin_end_announcement(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  update public.announcements set ends_at = now() where id = p_id and (ends_at is null or ends_at > now());
end $$;

create or replace function public.admin_announcements() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'body', a.body, 'created_at', a.created_at, 'ends_at', a.ends_at,
      'live', a.starts_at <= now() and (a.ends_at is null or a.ends_at > now())) order by a.created_at desc) from (select * from public.announcements order by created_at desc limit 50) a), '[]'::jsonb);
end $$;

create or replace function public.get_announcements() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'body', a.body, 'created_at', a.created_at) order by a.created_at desc), '[]'::jsonb)
  from public.announcements a where a.starts_at <= now() and (a.ends_at is null or a.ends_at > now());
$$;

-- Keep customer details only as long as needed: blank them on orders closed more than p_days ago.
create or replace function public.purge_customer_details(p_days int default 180) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is not null and not public.is_admin() then raise exception 'Not allowed.'; end if;
  update public.orders set customer_name = 'Customer', customer_phone = '', address = '', rider_phone = '', delivery_lat = null, delivery_lng = null,
    customer_details_purged = true
  where not customer_details_purged and status in ('delivered', 'cancelled') and done_at < now() - make_interval(days => greatest(p_days, 30));
  get diagnostics n = row_count;
  -- the same for deleted shops' copies: names, phones and addresses go; the orders, money and chats stay
  update public.archives a set purged = true, data = jsonb_set(a.data, '{orders}', (select coalesce(jsonb_agg(o || jsonb_build_object('customer_name', 'Customer',
      'customer_phone', '', 'address', '', 'rider_phone', '', 'delivery_lat', null, 'delivery_lng', null) order by (o->>'id')::bigint), '[]'::jsonb)
      from jsonb_array_elements(a.data->'orders') o))
  where not a.purged and a.created_at < now() - make_interval(days => greatest(p_days, 30));
  insert into public.audit_log (actor, action, detail) values (auth.uid(), 'purge_customer_details', n || ' orders, older than ' || greatest(p_days, 30) || ' days');
  return n;
end $$;

create or replace function public.touch_shop() returns void
language plpgsql security definer set search_path = public as $$
declare v_shop uuid := public.my_shop_id();
begin
  update public.shops set last_active_at = now() where id = v_shop and last_active_at < now() - interval '10 minutes';
  if v_shop is not null then perform public.tidy(v_shop); end if;
end $$;

-- Tidy-up, every 10 minutes (and whenever a shop opens its app or a customer orders):
--   unpaid orders cancel after 48 hours (unless the customer says they've paid), and their items go back on sale;
--   a refund sent with a receipt counts as received if the customer hasn't answered in 48 hours.
create or replace function public.tidy(p_shop uuid default null) returns int
language plpgsql security definer set search_path = public as $$
declare ids bigint[]; m int;
begin
  perform set_config('shopdesk.system', 'on', true);
  with gone as (
    update public.orders o set status = 'cancelled', done_at = now(), cancel_reason = 'unpaid'
    where o.status = 'awaiting' and o.amount_paid = 0 and not o.customer_says_paid and o.created_at < now() - interval '48 hours'
      and (p_shop is null or o.shop_id = p_shop)
    returning o.id)
  select coalesce(array_agg(id), '{}') into ids from gone;
  perform public.restock(ids);
  -- your Log keeps a line for everything ShopDesk does by itself
  insert into public.audit_log (actor, action, shop_id, detail)
  select null, 'auto_cancel', o.shop_id, left('Not paid in 48 hours: ' || string_agg(public.order_code(s.order_prefix, o.id), ', ' order by o.id), 300)
  from public.orders o join public.shops s on s.id = o.shop_id where o.id = any(ids) group by o.shop_id;
  with ok as (
    update public.problems set owed_paid_at = now(), owed_cleared_by = 'auto', refund_received_at = coalesce(refund_received_at, now())
    where owed_amount is not null and owed_paid_at is null and owed_sent_at < now() - interval '48 hours' and owed_receipt is not null
      and owed_disputed_at is null and (p_shop is null or shop_id = p_shop)
    returning order_id, shop_id, owed_amount)
  insert into public.audit_log (actor, action, shop_id, detail)
  select null, 'auto_refund_ok', ok.shop_id, 'Order ' || public.order_code(s.order_prefix, ok.order_id) || ': ' || public.naira(ok.owed_amount)
    || ' refund counts as received (receipt sent, no reply from the customer in 48 hours)'
  from ok join public.shops s on s.id = ok.shop_id;
  get diagnostics m = row_count;
  perform set_config('shopdesk.system', '', true);
  return cardinality(ids) + m;
end $$;

-- Sends the nudges that are due (the database runs it every hour). p_hour stands in for the Lagos hour, for tests.
--   orders_waiting: new orders not confirmed, or customers who say they paid, waiting over 3 hours while the shop hasn't
--                   opened ShopDesk; at most once every 20 hours, from 7am to 9pm
--   no_products:    approved over a day ago with nothing for sale; up to 3 times, 2 days apart, from 9am to 8pm
--   quiet:          has products but hasn't opened ShopDesk in 5 days; once a week, up to 4 times until it comes back,
--                   from 9am to 8pm
create or replace function public.nudge_shops(p_hour int default null) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; h int := coalesce(p_hour, extract(hour from now() at time zone 'Africa/Lagos')::int);
begin
  perform set_config('shopdesk.system', 'on', true);
  if h between 7 and 21 then
    for r in
      select s.id, s.owner_id, count(*)::int as c from public.shops s join public.orders o on o.shop_id = s.id
      where s.status = 'active' and o.status = 'awaiting' and (o.confirmed_at is null or o.customer_says_paid)
        and o.created_at < now() - interval '3 hours' and s.last_active_at < now() - interval '3 hours'
        and not exists (select 1 from public.shop_nudges sn where sn.shop_id = s.id and sn.kind = 'orders_waiting' and sn.sent_at > now() - interval '20 hours')
      group by s.id, s.owner_id
    loop
      perform public.notify(r.owner_id, null, 'nudge',
        case when r.c = 1 then '1 order is waiting for you' else r.c || ' orders are waiting for you' end,
        'Confirm them and check payments, so your customers can get their things. Unpaid orders cancel after 48 hours.', '/#orders');
      insert into public.shop_nudges (shop_id, kind) values (r.id, 'orders_waiting');
      n := n + 1;
    end loop;
  end if;
  if h between 9 and 20 then
    for r in
      select s.id, s.owner_id from public.shops s
      where s.status = 'active' and coalesce(s.reviewed_at, s.created_at) < now() - interval '1 day'
        and not exists (select 1 from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin)
        and (select count(*) from public.shop_nudges sn where sn.shop_id = s.id and sn.kind = 'no_products') < 3
        and not exists (select 1 from public.shop_nudges sn where sn.shop_id = s.id and sn.kind = 'no_products' and sn.sent_at > now() - interval '2 days')
    loop
      perform public.notify(r.owner_id, null, 'nudge', 'Add your first product',
        'Your shop is open, but customers can''t order until it has something to sell. A photo, a name and a price is all it takes.', '/#stock');
      insert into public.shop_nudges (shop_id, kind) values (r.id, 'no_products');
      n := n + 1;
    end loop;
    for r in
      select s.id, s.owner_id, s.slug,
        (select count(distinct coalesce(o.customer_id::text, o.customer_phone)) from public.orders o where o.shop_id = s.id and o.status in ('paid', 'out', 'delivered'))::int as buyers
      from public.shops s
      where s.status = 'active' and s.last_active_at < now() - interval '5 days'
        and exists (select 1 from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin)
        and (select count(*) from public.shop_nudges sn where sn.shop_id = s.id and sn.kind = 'quiet' and sn.sent_at > s.last_active_at) < 4
        and not exists (select 1 from public.shop_nudges sn where sn.shop_id = s.id and sn.kind = 'quiet' and sn.sent_at > now() - interval '7 days')
    loop
      perform public.notify(r.owner_id, null, 'nudge',
        case when r.buyers > 0 then 'Your customers are waiting' else 'Share your shop today' end,
        case when r.buyers > 0 then r.buyers || case when r.buyers = 1 then ' person has' else ' people have' end || ' bought from you on ShopDesk. Add something new and post your link on your status.'
          else 'Post shopdesk.com.ng/' || r.slug || ' on your WhatsApp status. Customers order straight from it.' end,
        '/#shop');
      insert into public.shop_nudges (shop_id, kind) values (r.id, 'quiet');
      n := n + 1;
    end loop;
  end if;
  return n;
end $$;
revoke all on function public.nudge_shops(int) from public, anon, authenticated;

-- Reminds customers to pay (the database runs it every hour, with the shop nudges). An unpaid order the customer can pay
-- right now (its delivery fee is set, and it isn't waiting for the shop to pick a courier) gets two reminders, from 7am to
-- 9pm Lagos time: 3 hours after it was placed, and 36 hours after (unpaid orders cancel at 48 hours). A reminder that falls
-- at night goes in the morning; if the second is already due by then, only the second goes. Nothing once the customer says
-- they've paid, the shop has the money, the order is cancelled or the shop isn't open. p_hour stands in for the Lagos hour, for tests.
create or replace function public.remind_buyers(p_hour int default null) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; h int := coalesce(p_hour, extract(hour from now() at time zone 'Africa/Lagos')::int); v_end timestamp; v_last boolean;
begin
  if h not between 7 and 20 then return 0; end if;
  perform set_config('shopdesk.system', 'on', true);
  for r in
    select o.id, o.customer_id, o.public_token, o.created_at, s.name, public.order_code(s.order_prefix, o.id) as code,
      o.items_total + case when o.delivery_paid_by = 'customer' then coalesce(o.delivery_fee, 0) else 0 end as due
    from public.orders o join public.shops s on s.id = o.shop_id cross join public.settings st
    where st.id = 1 and o.status = 'awaiting' and o.amount_paid = 0 and not o.customer_says_paid and o.customer_id is not null
      and s.status = 'active' and o.created_at between now() - interval '48 hours' and now() - interval '3 hours'
      and not (o.mode = 'delivery' and o.delivery_paid_by = 'customer' and o.delivery_fee is null)
      and not ((st.delivery_on or s.pay_test) and o.mode = 'delivery' and o.delivery_by <> 'shopdesk' and o.confirmed_at is null)
      and (o.reminders = 0 or (o.reminders = 1 and o.created_at < now() - interval '36 hours'))
    order by o.id
  loop
    v_last := r.created_at < now() - interval '36 hours';
    v_end := (r.created_at + interval '48 hours') at time zone 'Africa/Lagos';
    perform public.notify(r.customer_id, r.id, 'pay_reminder', r.name,
      case when v_last then r.code || ' cancels at ' || lower(to_char(v_end, 'FMHH12:MIAM'))
          || case when v_end::date = (now() at time zone 'Africa/Lagos')::date then ' today' else ' tomorrow' end
          || ' if it isn''t paid. Pay ' || public.naira(r.due) || ' to keep it.'
        else r.code || ' is waiting for ' || public.naira(r.due) || '. Pay to keep your order.' end,
      '/o/' || r.public_token);
    update public.orders set reminders = case when v_last then 2 else 1 end, reminded_at = now() where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.remind_buyers(int) from public, anon, authenticated;

-- ---------- records: your private copies ----------
-- Everything a shop had, as one copy: the shop, its owner's email, products, every order (with items, payments, the full
-- chat and the problem), reports and plan payments.
create or replace function public.shop_snapshot(p_shop uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('shop', to_jsonb(s), 'owner_email', (select email from auth.users where id = s.owner_id), 'saved_at', now(),
    'products', (select coalesce(jsonb_agg(to_jsonb(p) || jsonb_build_object('options', (select coalesce(jsonb_agg(to_jsonb(po) order by po.sort_order), '[]'::jsonb)
        from public.product_options po where po.product_id = p.id)) order by p.created_at), '[]'::jsonb) from public.products p where p.shop_id = s.id),
    'orders', (select coalesce(jsonb_agg(public.admin_order_json(o.id) || jsonb_build_object('customer_id', o.customer_id, 'customer_phone', o.customer_phone,
        'address', o.address, 'rider_phone', o.rider_phone, 'delivery_lat', o.delivery_lat, 'delivery_lng', o.delivery_lng,
        'chat', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'sender', m.sender, 'body', m.body, 'photo', m.photo, 'flag', m.flag, 'created_at', m.created_at) order by m.id), '[]'::jsonb)
          from public.messages m where m.order_id = o.id),
        'problem_detail', (select to_jsonb(p) from public.problems p where p.order_id = o.id)) order by o.id), '[]'::jsonb)
      from public.orders o where o.shop_id = s.id),
    'reports', (select coalesce(jsonb_agg(to_jsonb(r) order by r.id), '[]'::jsonb) from public.reports r where r.shop_id = s.id),
    'plan_payments', (select coalesce(jsonb_agg(to_jsonb(pp) order by pp.id), '[]'::jsonb) from public.plan_payments pp where pp.shop_id = s.id))
  from public.shops s where s.id = p_shop;
$$;
-- However a shop is deleted (by you, or because its account was removed in Supabase), the copy is made first.
create or replace function public.shops_archive() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.archives (shop_id, shop_name, slug, owner_email, reason, deleted_by, data)
  values (old.id, old.name, old.slug, (select email from auth.users where id = old.owner_id),
    left(coalesce(nullif(current_setting('shopdesk.delete_reason', true), ''), 'The shop''s account was deleted.'), 300), auth.uid(), public.shop_snapshot(old.id));
  return old;
end $$;
drop trigger if exists shops_archive on public.shops;
create trigger shops_archive before delete on public.shops for each row execute function public.shops_archive();

-- Find any order by its code (FG-24, or just 24): the order, its shop, problem and reports. A deleted shop's order comes
-- from its copy (download the copy to read that chat). Each lookup goes in the audit log.
create or replace function public.admin_find_order(p_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare d text := substring(coalesce(p_code, '') from '([0-9]{1,18})\s*$'); v public.orders; s public.shops; a public.archives;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  if d is null then raise exception 'Type an order code, like FG-24.'; end if;
  select * into v from public.orders where id = d::bigint;
  if found then
    select * into s from public.shops where id = v.shop_id;
    insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'order_lookup', s.id, 'Order ' || public.order_code(s.order_prefix, v.id));
    return jsonb_build_object('order', public.admin_order_json(v.id),
      'shop', jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'status', s.status),
      'customer', jsonb_build_object('id', v.customer_id, 'name', v.customer_name, 'email', (select email from auth.users where id = v.customer_id),
        'blocked', public.is_blocked(v.customer_id)),
      'problem', (select jsonb_build_object('kind', public.kind_text(p.kind), 'details', p.details, 'photos', p.photos, 'reply', p.reply, 'reply_note', p.reply_note,
          'reply_photos', p.reply_photos, 'refund_amount', p.refund_amount, 'status', public.problem_status(p), 'decision', p.decision, 'decision_note', p.decision_note, 'owed_amount', p.owed_amount,
          'owed_sent_at', p.owed_sent_at, 'owed_receipt', p.owed_receipt, 'owed_disputed_at', p.owed_disputed_at, 'owed_paid_at', p.owed_paid_at,
          'owed_cleared_by', p.owed_cleared_by, 'created_at', p.created_at) from public.problems p where p.order_id = v.id),
      'reports', (select coalesce(jsonb_agg(jsonb_build_object('reason', r.reason, 'about', r.about, 'created_at', r.created_at, 'resolved_at', r.resolved_at,
          'resolved_note', r.resolved_note) order by r.id), '[]'::jsonb) from public.reports r where r.order_id = v.id));
  end if;
  select * into a from public.archives where data->'orders' @> jsonb_build_array(jsonb_build_object('id', d::bigint)) order by id desc limit 1;
  if found then
    insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'order_lookup', a.shop_id, 'Order ' || d || ' (deleted shop ' || a.shop_name || ')');
    return jsonb_build_object('archive', jsonb_build_object('id', a.id, 'shop', a.shop_name, 'slug', a.slug, 'deleted_at', a.created_at, 'reason', a.reason),
      'order', (select o - 'chat' - 'customer_phone' - 'address' - 'rider_phone' - 'delivery_lat' - 'delivery_lng'
        from jsonb_array_elements(a.data->'orders') o where o->>'id' = d limit 1));
  end if;
  raise exception 'No order % found.', trim(p_code);
end $$;

-- Deleted shops, newest first (without the copies themselves).
create or replace function public.admin_archives() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'shop', a.shop_name, 'slug', a.slug, 'email', a.owner_email, 'reason', a.reason,
      'deleted_at', a.created_at, 'by', u.email, 'orders', jsonb_array_length(a.data->'orders'), 'products', jsonb_array_length(a.data->'products'),
      'reports', jsonb_array_length(a.data->'reports')) order by a.created_at desc)
    from public.archives a left join auth.users u on u.id = a.deleted_by), '[]'::jsonb);
end $$;

-- One deleted shop's full copy, for you to download. Needs a reason; it goes in the audit log.
create or replace function public.admin_archive(p_id bigint, p_reason text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.archives;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  if char_length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Write why you''re opening it (it goes in the log).'; end if;
  select * into a from public.archives where id = p_id;
  if not found then raise exception 'Not found.'; end if;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'archive_view', a.shop_id, left(a.shop_name || '. Reason: ' || trim(p_reason), 300));
  return a.data;
end $$;

-- ---------- in-app messages to customers, and the month-end report ----------
-- A shop writes to one of its customers inside ShopDesk ("We miss you, new stock is in"). It shows on that shop in the
-- customer's Shops tab, with a phone alert. Only customers who have ordered from the shop, one message a week each,
-- 50 a day per shop, and no account numbers (those belong in an order's chat, where the scam check runs).
create or replace function public.message_customer(p_customer uuid, p_body text) returns void
language plpgsql security definer set search_path = public as $$
declare s public.shops; b text := left(trim(coalesce(p_body, '')), 300);
begin
  select * into s from public.shops where owner_id = auth.uid();
  if not found then raise exception 'Not allowed.'; end if;
  if s.status <> 'active' then raise exception 'Your shop isn''t open right now.'; end if;
  if b = '' then raise exception 'Write a message.'; end if;
  if p_customer is null or not exists (select 1 from public.orders where shop_id = s.id and customer_id = p_customer) then
    raise exception 'You can only message customers who have ordered from you.'; end if;
  if exists (select 1 from regexp_matches(regexp_replace(b, '[\s.-]', '', 'g'), '\d+', 'g') x where char_length(x[1]) >= 10) then
    raise exception 'Send account and phone numbers in an order''s chat instead.'; end if;
  if exists (select 1 from public.notifications where user_id = p_customer and kind = 'shop_message' and url = '/' || s.slug
             and created_at > now() - interval '7 days') then
    raise exception 'You messaged this customer in the last 7 days. Try again later.'; end if;
  if (select count(*) from public.notifications where kind = 'shop_message' and url = '/' || s.slug and created_at > now() - interval '1 day') >= 50 then
    raise exception 'That''s 50 messages today. Try again tomorrow.'; end if;
  perform public.notify(p_customer, null, 'shop_message', s.name, b, '/' || s.slug);
end $$;

-- On the last day of each month (9pm in Lagos, from cron below) every open shop gets "Your November report is ready",
-- which opens that month's report in the app. p_today is for tests. Sends once per shop per month.
create or replace function public.send_monthly_reports(p_today date default null) returns int
language plpgsql security definer set search_path = public as $$
declare
  v_today date := coalesce(p_today, (now() at time zone 'Africa/Lagos')::date);
  v_first date := date_trunc('month', v_today)::date;
  v_start timestamptz := v_first::timestamp at time zone 'Africa/Lagos';
  v_key text := to_char(v_today, 'YYYY-MM');
  s public.shops; v_in bigint; v_orders int; v_out bigint; v_left bigint; n int := 0;
begin
  if auth.uid() is not null and not public.is_admin() then raise exception 'Not allowed.'; end if;
  if extract(day from v_today + 1) <> 1 then return 0; end if; -- only on the last day of the month
  perform set_config('shopdesk.system', 'on', true);
  for s in select * from public.shops where status = 'active' loop
    if exists (select 1 from public.notifications where user_id = s.owner_id and kind = 'monthly_report' and url = '/?report=' || v_key || '#sales') then
      continue; end if;
    -- money in for goods (each payment's delivery part is the rider's), orders placed, money out
    select coalesce(sum(case when o.delivery_paid_by = 'customer' and coalesce(o.delivery_fee, 0) > 0
                             then round(p.amount::numeric * o.items_total / (o.items_total + o.delivery_fee)) else p.amount end), 0)
      into v_in from public.payments p join public.orders o on o.id = p.order_id
      where p.shop_id = s.id and p.created_at >= v_start;
    select count(*) into v_orders from public.orders where shop_id = s.id and status <> 'cancelled' and created_at >= v_start;
    -- "left" only for shops that note their own spending (the ShopDesk plan alone isn't the whole picture)
    select case when count(*) filter (where kind <> 'shopdesk') > 0 then coalesce(sum(amount), 0) else 0 end into v_out
      from public.money_out where shop_id = s.id and spent_on between v_first and v_today;
    v_left := v_in - v_out;
    perform public.notify(s.owner_id, null, 'monthly_report', 'Your ' || to_char(v_today, 'FMMonth') || ' report is ready',
      public.naira(v_in::int) || ' in from ' || v_orders || ' order' || case when v_orders = 1 then '' else 's' end ||
      case when v_out > 0 then ' · ' || case when v_left < 0 then '-' else '' end || public.naira(abs(v_left)::int) || ' left after money out' else '' end ||
      '. Tap to see it.', '/?report=' || v_key || '#sales');
    n := n + 1;
  end loop;
  return n;
end $$;

-- Function rights: customers may only use the order-page functions.
revoke all on all functions in schema public from public, anon;
grant execute on function public.get_storefront(text), public.get_order_public(uuid), public.report_shop(text, text, text, uuid), public.customer_says_paid(uuid), public.customer_received(uuid) to anon, authenticated;
grant execute on function public.place_order(text, jsonb, jsonb) to authenticated;
grant execute on function public.is_admin(), public.my_shop_id(), public.set_delivery_fee(bigint, int), public.confirm_payment(bigint, text, int), public.mark_customer_says_paid(bigint),
  public.advance_order(bigint), public.add_stock(uuid, int), public.add_option_stock(uuid, int), public.save_product(uuid, jsonb), public.delete_product(uuid), public.touch_shop(), public.admin_overview(), public.admin_reports(),
  public.admin_resolve_report(bigint, text), public.admin_set_shop_status(uuid, text, text), public.admin_delete_shop(uuid, text, text), public.admin_review_shop(uuid, boolean, text), public.admin_support_view(uuid, text), public.admin_audit_log(),
  public.purge_customer_details(int), public.admin_attention(), public.admin_growth(), public.admin_shop_detail(uuid), public.admin_hide_product(uuid, boolean, text),
  public.admin_save_settings(jsonb),
  public.admin_post_announcement(text, text, int), public.admin_end_announcement(bigint), public.admin_announcements(), public.get_announcements(),
  public.my_orders(), public.my_past_items(), public.my_purchases(date, date), public.claim_orders(uuid[]), public.confirm_order(bigint), public.hand_to_rider(bigint, text, text, timestamptz), public.mark_ready(bigint, timestamptz),
  public.my_account(), public.pack_item(bigint, boolean), public.set_packing_photo(bigint, text), public.answer_problem(bigint, text, text, int, text[]),
  public.report_problem(uuid, text, text, text[]), public.problem_customer(uuid, text), public.admin_problems(), public.admin_decide_problem(bigint, text, text, int),
  public.send_message(bigint, text, text), public.mark_read(bigint, text), public.save_push_sub(text, text, text), public.delete_push_sub(text),
  public.refund_sent(bigint, text), public.admin_clear_owed(bigint, text), public.admin_order_chat(bigint, text), public.cancel_order(bigint, text, text),
  public.customer_cancel(uuid), public.report_message(bigint, text), public.admin_block_user(uuid, boolean, text),
  public.admin_find_order(text), public.admin_archives(), public.admin_archive(bigint, text),
  public.seen_app(), public.my_email_settings(), public.set_email_alerts(boolean), public.message_customer(uuid, text) to authenticated;
-- the "Stop these emails" page works without signing in (the secret link is the key)
grant execute on function public.email_by_token(uuid, boolean) to anon, authenticated;
revoke execute on function public.owned_order(bigint) from authenticated;
revoke execute on function public.shops_watch_changes() from authenticated;
revoke execute on function public.customer_addresses_keep() from authenticated;
revoke execute on function public.shop_open(public.shops) from authenticated;
revoke execute on function public.has_shop(uuid), public.has_shopped(uuid), public.shops_one_role(), public.customer_order(uuid) from authenticated;
revoke execute on function public.order_prefix_for(text), public.order_code(text, bigint), public.problem_status(public.problems), public.can_report(public.orders),
  public.shops_set_prefix() from authenticated;
revoke execute on function public.naira(int), public.lagos_time(timestamptz), public.kind_text(text), public.shop_owes(uuid), public.can_chat(public.orders),
  public.notify(uuid, bigint, text, text, text, text), public.notify_admins(text, text, text, text), public.orders_notify(), public.shops_notify_admins(),
  public.admin_order_json(bigint), public.push_claim(int), public.push_drop(text[]), public.push_key(), public.push_key_init(text, jsonb),
  public.is_blocked(uuid), public.report_block(uuid), public.cancel_text(text), public.tidy(uuid),
  public.admin_chat_free(public.orders), public.shop_snapshot(uuid), public.shops_archive(), public.email_claim(int), public.email_unclaim(uuid, bigint[]) from authenticated;
revoke execute on function public.restock(bigint[]), public.product_options_sync(), public.json_int(jsonb) from authenticated;
revoke execute on function public.send_monthly_reports(date) from authenticated;

-- Who may see or add a photo in an order's folder (order-photos/<order number>/...): the shop, the customer who placed it, and you.
-- Shops add packing photos (pack-...), answer photos (v-...) and refund receipts (r-...); customers add problem photos (c-...);
-- both add chat photos (m-...). The ShopDesk chat's photos are in order-photos/shop-<shop id>/m-...: the shop and you.
create or replace function public.order_photo_access(p_name text, p_upload boolean default false) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare f text := split_part(coalesce(p_name, ''), '/', 1); v public.orders; f2 text := split_part(coalesce(p_name, ''), '/', 2);
begin
  if f ~ '^shop-[0-9a-f-]{36}$' then
    return coalesce((substr(f, 6) = public.my_shop_id()::text or public.is_admin()) and (not p_upload or f2 ~ '^m-'), false);
  end if;
  if f !~ '^[0-9]{1,18}$' then return false; end if;
  select * into v from public.orders where id = f::bigint;
  -- a deleted shop's order: its photos are kept for you (Records)
  if not found then return coalesce(not p_upload and public.is_admin(), false); end if;
  if p_upload then
    return coalesce((v.shop_id = public.my_shop_id() and f2 ~ '^(pack|v|m|r)-') or (v.customer_id = auth.uid() and f2 ~ '^(c|m)-'), false);
  end if;
  return coalesce(v.shop_id = public.my_shop_id() or v.customer_id = auth.uid() or public.is_admin(), false);
end $$;

-- ---------- product photos ----------
create or replace function public.product_photo_unused(p_name text) returns boolean
language sql stable security definer set search_path = public as $$
  select not exists (select 1 from public.products where photo_path = p_name) and not exists (select 1 from public.order_items where photo_path = p_name);
$$;
revoke execute on function public.product_photo_unused(text) from public, anon;
grant execute on function public.product_photo_unused(text) to authenticated;
insert into storage.buckets (id, name, public) values ('product-photos', 'product-photos', true) on conflict (id) do nothing;
drop policy if exists photos_owner_insert on storage.objects;
create policy photos_owner_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'product-photos' and (storage.foldername(name))[1] = public.my_shop_id()::text);
-- A shop can remove its own photo only while no product or order uses it (an upload that didn't save).
drop policy if exists photos_owner_read on storage.objects;
create policy photos_owner_read on storage.objects for select to authenticated
  using (bucket_id = 'product-photos' and (storage.foldername(name))[1] = public.my_shop_id()::text);
drop policy if exists photos_owner_delete on storage.objects;
create policy photos_owner_delete on storage.objects for delete to authenticated
  using (bucket_id = 'product-photos' and (storage.foldername(name))[1] = public.my_shop_id()::text and public.product_photo_unused(name));
-- you (the admin) can remove a photo by hand (say, one that breaks the rules); deleting a shop keeps its photos for Records
drop policy if exists photos_admin_delete on storage.objects;
create policy photos_admin_delete on storage.objects for delete to authenticated
  using (bucket_id = 'product-photos' and public.is_admin());

-- ---------- order photos (private) ----------
revoke execute on function public.order_photo_access(text, boolean) from public, anon;
grant execute on function public.order_photo_access(text, boolean) to authenticated;
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('order-photos', 'order-photos', false, 5242880, array['image/jpeg'])
  on conflict (id) do nothing;
drop policy if exists order_photos_insert on storage.objects;
create policy order_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'order-photos' and public.order_photo_access(name, true));
drop policy if exists order_photos_read on storage.objects;
create policy order_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'order-photos' and public.order_photo_access(name, false));
-- you (the admin) can remove them when you delete a shop
drop policy if exists order_photos_admin_delete on storage.objects;
create policy order_photos_admin_delete on storage.objects for delete to authenticated
  using (bucket_id = 'order-photos' and public.is_admin());

-- ---------- live updates ----------
-- New alerts and chat messages reach the app the moment they're written (Supabase Realtime, which still checks the read rules above).
do $rt$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'notifications') then
      alter publication supabase_realtime add table public.notifications;
    end if;
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'messages') then
      alter publication supabase_realtime add table public.messages;
    end if;
  end if;
end $rt$;

-- ---------- tidy-up every 10 minutes ----------
-- Needs Supabase's pg_cron (Database -> Extensions -> pg_cron). Without it, tidy-up still runs whenever a shop opens its app
-- or a customer places an order.
do $cron$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'shopdesk-tidy';
    perform cron.schedule('shopdesk-tidy', '*/10 * * * *', 'select public.tidy()');
  end if;
end $cron$;
-- The email backup: every 5 minutes the database asks the push sender to send what's due. Needs pg_cron and pg_net
-- (Database -> Extensions). Without them, emails still go out whenever anyone uses ShopDesk. The address is your project's.
do $mail$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'shopdesk-email';
    perform cron.schedule('shopdesk-email', '*/5 * * * *',
      $job$select net.http_post(url := 'https://buvzjgzoctmpgthelddr.supabase.co/functions/v1/push', body := '{"action":"email"}'::jsonb)$job$);
  end if;
end $mail$;
-- The month-end report: 9pm Lagos time (8pm UTC) on the 28th to the 31st; send_monthly_reports only acts on the last day.
-- With pg_net it also asks the push sender to send the phone alerts straight away.
do $monthly$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'shopdesk-monthly';
    if exists (select 1 from pg_extension where extname = 'pg_net') then
      perform cron.schedule('shopdesk-monthly', '0 20 28-31 * *',
        $job$select public.send_monthly_reports(); select net.http_post(url := 'https://buvzjgzoctmpgthelddr.supabase.co/functions/v1/push', body := '{"action":"flush"}'::jsonb)$job$);
    else
      perform cron.schedule('shopdesk-monthly', '0 20 28-31 * *', 'select public.send_monthly_reports()');
    end if;
  end if;
end $monthly$;
-- Nudges, payment reminders, cart reminders and shop summaries every hour (each function decides what is due), then the
-- push sender sends them straight away. Needs pg_cron and pg_net.
do $nudge$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'shopdesk-nudge';
    perform cron.schedule('shopdesk-nudge', '7 * * * *',
      $job$select public.nudge_shops(); select public.remind_buyers(); select public.remind_carts(); select public.shop_summaries(); select net.http_post(url := 'https://buvzjgzoctmpgthelddr.supabase.co/functions/v1/push', body := '{"action":"flush"}'::jsonb)$job$);
  end if;
end $nudge$;

-- Ratings and Shops near you: anyone can read them; only customers rate.
revoke all on function public.short_name(text), public.shop_rating(uuid), public.rate_shop(uuid, int, text), public.my_shop_rating(uuid),
  public.shop_reviews(text), public.shops_near() from public, anon, authenticated;
grant execute on function public.shop_reviews(text), public.shops_near() to anon, authenticated;
grant execute on function public.rate_shop(uuid, int, text), public.my_shop_rating(uuid) to authenticated;

-- Invites: shops see their own; Admin sees them all.

-- ---------- Pay online (Paystack) and ShopDesk Delivery (Shipbubble), off until switched on in Admin ----------
alter table public.settings add column if not exists online_pay_on boolean not null default false;
alter table public.settings add column if not exists delivery_on boolean not null default false;
alter table public.settings add column if not exists delivery_margin integer not null default 0 check (delivery_margin between 0 and 20000);
-- who pays Paystack's fee: the customer (added on top when they choose to pay online, so the shop gets the full amount),
-- the shop (taken from its share), or ShopDesk (when the delivery fee is in the payment)
alter table public.settings add column if not exists paystack_fee_by text not null default 'customer';
alter table public.settings drop constraint if exists settings_paystack_fee_by_check;
alter table public.settings add constraint settings_paystack_fee_by_check check (paystack_fee_by in ('customer', 'shop', 'shopdesk'));
alter table public.settings alter column paystack_fee_by set default 'customer';
-- ShopDesk's own fee on each online payment (naira), paid by the customer on top, like the card fee
alter table public.settings add column if not exists online_service_fee integer not null default 50 check (online_service_fee between 0 and 1000);

alter table public.shops add column if not exists pickup_address text not null default '' check (char_length(pickup_address) <= 200);
alter table public.shops add column if not exists pickup_code bigint;
alter table public.shops add column if not exists paystack_subaccount text;
alter table public.shops add column if not exists paystack_for text;
grant update (pickup_address) on public.shops to authenticated;

-- a new pickup address has to be checked by the courier service again
create or replace function public.shops_pickup_reset() returns trigger
language plpgsql as $$
begin
  if new.pickup_address is distinct from old.pickup_address then new.pickup_code := null; end if;
  return new;
end $$;
drop trigger if exists shops_pickup_reset on public.shops;
create trigger shops_pickup_reset before update on public.shops for each row execute function public.shops_pickup_reset();

alter table public.orders add column if not exists delivery_by text not null default 'shop' check (delivery_by in ('shop', 'shopdesk'));
alter table public.orders add column if not exists delivery_quotes jsonb;
alter table public.orders add column if not exists delivery_quote jsonb;


-- Each time a customer starts paying online. amount and delivery_part are in naira.
create table if not exists public.online_payments (
  reference text primary key check (char_length(reference) between 8 and 60),
  order_id bigint not null references public.orders(id) on delete cascade,
  shop_id uuid not null references public.shops(id) on delete cascade,
  amount integer not null check (amount > 0),
  delivery_part integer not null default 0 check (delivery_part >= 0),
  fee integer not null default 0 check (fee >= 0), -- Paystack's fee, paid by the customer on top of amount
  service integer not null default 0 check (service >= 0), -- ShopDesk's fee, paid by the customer on top of amount
  status text not null default 'started' check (status in ('started', 'paid', 'short')),
  created_at timestamptz not null default now(),
  paid_at timestamptz
);
create index if not exists online_payments_order on public.online_payments (order_id);
alter table public.online_payments enable row level security;
revoke all on public.online_payments from anon, authenticated;

-- ShopDesk Delivery bookings. cost: what the courier took from ShopDesk's wallet; price: what the customer paid for delivery.
create table if not exists public.shipments (
  order_id bigint primary key references public.orders(id) on delete cascade,
  shop_id uuid not null references public.shops(id) on delete cascade,
  sb_order text unique,
  courier text not null default '' check (char_length(courier) <= 80),
  status text not null default 'pending' check (char_length(status) <= 40),
  tracking_url text check (char_length(tracking_url) <= 300),
  tracking_code text check (char_length(tracking_code) <= 80),
  rider jsonb,
  steps jsonb not null default '[]'::jsonb,
  cost integer not null default 0 check (cost >= 0),
  price integer not null default 0 check (price >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists shipments_shop on public.shipments (shop_id, created_at desc);
alter table public.shipments enable row level security;
drop policy if exists shipments_own on public.shipments;
create policy shipments_own on public.shipments for select to authenticated using (shop_id = public.my_shop_id());
revoke all on public.shipments from anon, authenticated;
grant select on public.shipments to authenticated;

-- Is ShopDesk Delivery on for this shop: on for everyone, or a test shop (marked in Admin), which can try it while it is
-- off for everyone else, like paying online.
create or replace function public.delivery_on_for(p_shop uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select st.delivery_on or coalesce((select pay_test from public.shops where id = p_shop), false) from public.settings st where st.id = 1;
$$;
revoke all on function public.delivery_on_for(uuid) from public, anon, authenticated;

-- What the apps need to know: is Pay online on, is ShopDesk Delivery on. p_shop: the shop being looked at (its link
-- name); without it, the shop of the person asking. A test shop has ShopDesk Delivery even while it is off.
drop function if exists public.money_switches();
create or replace function public.money_switches(p_shop text default null) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('online', st.online_pay_on, 'fee_by', st.paystack_fee_by,
    'delivery', st.delivery_on or exists (select 1 from public.shops s where s.pay_test
      and (case when p_shop is null then s.owner_id = auth.uid() else s.slug = p_shop end)))
  from public.settings st where st.id = 1;
$$;

-- Everything the money function needs to get courier prices for a new delivery order (the shop's own order, unpaid).
-- ShopDesk Delivery is paid online, so the shop's payout account has to be one Paystack can pay.
create or replace function public.money_quote_info(p_order bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); s public.shops; st public.settings;
begin
  select * into st from public.settings where id = 1;
  if not public.delivery_on_for(v.shop_id) then raise exception 'ShopDesk Delivery isn''t on yet.'; end if;
  if v.mode <> 'delivery' then raise exception 'This order is a pick-up.'; end if;
  if v.status <> 'awaiting' or v.amount_paid > 0 then raise exception 'The fee is locked once paid.'; end if;
  if char_length(trim(v.address)) < 5 then raise exception 'This order has no delivery address.'; end if;
  select * into s from public.shops where id = v.shop_id;
  if char_length(trim(s.pickup_address)) < 5 then raise exception 'Add your pickup address on the Shop tab first.'; end if;
  if s.bank = 'Other bank' or s.account_number !~ '^[0-9]{10}$' then
    raise exception 'ShopDesk Delivery is paid online, so pick your bank by name under Your shop.'; end if;
  return jsonb_build_object(
    'order', jsonb_build_object('id', v.id, 'name', v.customer_name, 'phone', v.customer_phone, 'address', v.address, 'area', v.area,
      'lat', v.delivery_lat, 'lng', v.delivery_lng, 'email', (select email from auth.users where id = v.customer_id)),
    'shop', jsonb_build_object('id', s.id, 'name', s.name, 'phone', s.whatsapp, 'pickup_address', s.pickup_address, 'pickup_code', s.pickup_code,
      'sells', s.sells, 'email', (select email from auth.users where id = s.owner_id)),
    'items', (select jsonb_agg(jsonb_build_object('name', i.name, 'price', i.price, 'qty', i.qty) order by i.id) from public.order_items i where i.order_id = v.id),
    'margin', st.delivery_margin);
end $$;

-- The courier prices the money function got, kept on the order so the shop can only pick one of them.
create or replace function public.money_save_quotes(p_order bigint, p_quotes jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if v.status <> 'awaiting' or v.amount_paid > 0 then raise exception 'The fee is locked once paid.'; end if;
  update public.orders set delivery_quotes = jsonb_build_object('at', now(), 'list', coalesce(p_quotes, '[]'::jsonb)) where id = v.id;
end $$;

-- The shop picks a courier and the order is confirmed. When the customer pays delivery, that price is the delivery fee; when the
-- shop covers delivery, the price comes out of the customer's payment for the items.
create or replace function public.money_pick_quote(p_order bigint, p_courier text, p_service text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); q jsonb;
begin
  if v.status <> 'awaiting' or v.amount_paid > 0 then raise exception 'The fee is locked once paid.'; end if;
  if v.delivery_quotes is null or (v.delivery_quotes->>'at')::timestamptz < now() - interval '6 days' then raise exception 'Get the courier prices again.'; end if;
  select x into q from jsonb_array_elements(v.delivery_quotes->'list') x where x->>'courier_id' = p_courier and x->>'service_code' = p_service limit 1;
  if q is null then raise exception 'Get the courier prices again.'; end if;
  if v.delivery_paid_by <> 'customer' and v.items_total <= (q->>'price')::int then
    raise exception 'Delivery costs more than this order. Cancel it, or set Customer pays delivery for new orders.'; end if;
  update public.orders set delivery_fee = case when v.delivery_paid_by = 'customer' then (q->>'price')::int else delivery_fee end,
    delivery_by = 'shopdesk', delivery_quote = q, confirmed_at = coalesce(confirmed_at, now()) where id = v.id;
  return q;
end $$;

-- Starts an online payment: records the attempt and returns what Paystack needs. p_email: the payer's, when someone else pays
-- with the order's pay link (otherwise the customer's own).
create or replace function public.money_start(p_order bigint, p_ref text, p_email text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders; s public.shops; st public.settings; v_due int; v_delivery int; v_fee int; v_service int; v_debt int;
begin
  select * into st from public.settings where id = 1;
  select * into v from public.orders where id = p_order for update;
  if not found then raise exception 'Order not found.'; end if;
  select * into s from public.shops where id = v.shop_id;
  if not (st.online_pay_on or s.pay_test) then raise exception 'Paying online isn''t on yet. Pay by transfer for now.'; end if;
  if v.status not in ('awaiting', 'part') then raise exception 'This order is already paid or closed.'; end if;
  if v.mode = 'delivery' and v.delivery_paid_by = 'customer' and v.delivery_fee is null then raise exception 'Wait for the shop to confirm your order and its delivery fee.'; end if;
  if s.status <> 'active' then raise exception 'This shop isn''t taking orders.'; end if;
  v_due := v.items_total + case when v.delivery_paid_by = 'customer' then coalesce(v.delivery_fee, 0) else 0 end - v.amount_paid;
  if v_due <= 0 then raise exception 'Nothing is left to pay.'; end if;
  -- ShopDesk's part: the courier price, paid by the customer on top, or taken from the items when the shop covers delivery
  v_delivery := case when v.delivery_by = 'shopdesk' and v.amount_paid = 0 then
    case when v.delivery_paid_by = 'customer' then coalesce(v.delivery_fee, 0) else coalesce((v.delivery_quote->>'price')::int, 0) end else 0 end;
  v_service := st.online_service_fee;
  v_fee := case when st.paystack_fee_by = 'customer' then public.online_fee(v_due + v_service) else 0 end;
  v_debt := least(public.shop_debt_left(s.id), greatest(v_due - v_delivery, 0));
  insert into public.online_payments (reference, order_id, shop_id, amount, delivery_part, fee, service, debt_part)
  values (p_ref, v.id, v.shop_id, v_due, v_delivery, v_fee, v_service, v_debt);
  return jsonb_build_object('amount', v_due, 'delivery_part', v_delivery, 'debt_part', v_debt, 'fee', v_fee, 'service', v_service, 'fee_by', st.paystack_fee_by, 'order_id', v.id,
    'email', coalesce(p_email, (select email from auth.users where id = v.customer_id), 'order' || v.id || '@shopdesk.com.ng'),
    'shop', jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'bank', s.bank, 'account_number', s.account_number,
      'subaccount', s.paystack_subaccount, 'subaccount_for', s.paystack_for, 'test', s.pay_test));
end $$;

-- The customer pays their own order.
create or replace function public.money_start_payment(p_token uuid, p_ref text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders;
begin
  select * into v from public.orders where public_token = p_token;
  if not found then raise exception 'Order not found.'; end if;
  if v.customer_id is not null and v.customer_id is distinct from auth.uid() then raise exception 'Sign in with the account that placed this order.'; end if;
  return public.money_start(v.id, p_ref, null);
end $$;

-- Paystack confirmed the payment (the money function checked it with Paystack first). Safe to call twice for the same payment.
create or replace function public.money_paid(p_ref text, p_kobo bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.online_payments; v public.orders; v_due int; v_amt int; v_code text; v_by text; v_got int; v_refund int := 0;
  v_shop_got int; v_owed int := 0; v_left int; d record; v_take int; v_kept int := 0; v_revived boolean := false;
begin
  select * into p from public.online_payments where reference = p_ref for update;
  if not found then raise exception 'Unknown payment.'; end if;
  if p.status = 'paid' then return jsonb_build_object('order_id', p.order_id, 'already', true); end if;
  select * into v from public.orders where id = p.order_id for update;
  v_code := public.order_code((select order_prefix from public.shops where id = v.shop_id), v.id);
  v_by := initcap(p.provider);
  v_got := (coalesce(p_kobo, 0) / 100)::int;
  -- what the shop's share was, if it went straight to the shop
  v_shop_got := case when p.split then greatest(p.amount - p.delivery_part - p.debt_part, 0) else 0 end;

  -- less than was due (a short bank transfer): the order stays unpaid and it all goes back to the customer
  if v_got < p.amount + p.fee + p.service then
    if p.status = 'short' then return jsonb_build_object('order_id', p.order_id, 'short', true, 'refund', 0); end if;
    v_owed := least(v_shop_got, v_got);
    update public.online_payments set status = 'short', refund_amount = nullif(v_got, 0), refund_status = case when v_got > 0 then 'due' end
    where reference = p.reference;
    if v_owed > 0 then
      insert into public.shop_debts (shop_id, amount, reason, reference) values (p.shop_id, v_owed, 'Short payment refunded on ' || v_code, p.reference);
    end if;
    insert into public.audit_log (actor, action, shop_id, detail) values (null, 'online_short', p.shop_id,
      left(v_code || ': only ' || public.naira(v_got) || ' of ' || public.naira(p.amount + p.fee + p.service) || ' came in through ' || v_by
        || '. The order stays unpaid and it is being refunded (ref ' || p.reference || ').', 300));
    return jsonb_build_object('order_id', p.order_id, 'short', true, 'refund', v_got);
  end if;

  -- money for an order cancelled for not being paid in time: it comes back if its items are still there
  if v.status = 'cancelled' and v.cancel_reason = 'unpaid' and v.amount_paid = 0 and public.unstock(v.id) then
    update public.orders set status = 'awaiting', done_at = null, cancel_reason = null where id = v.id returning * into v;
    v_revived := true;
    insert into public.audit_log (actor, action, shop_id, detail) values (null, 'order_back', v.shop_id,
      left(v_code || ' was paid after it was cancelled for not being paid, so it is back on.', 300));
    perform public.shopdesk_says(v.shop_id, v_code || ' was cancelled for not being paid, then the payment came in. The items were still in stock, so the order is back on and paid. Pack it as usual.');
  end if;

  v_due := v.items_total + case when v.delivery_paid_by = 'customer' then coalesce(v.delivery_fee, 0) else 0 end - v.amount_paid;
  v_amt := least(p.amount, greatest(v_due, 0));
  update public.online_payments set status = 'paid', paid_at = now() where reference = p.reference;
  if v_amt > 0 and v.status in ('awaiting', 'part') then
    insert into public.payments (order_id, shop_id, amount, method) values (v.id, v.shop_id, v_amt, 'online');
    update public.orders set amount_paid = amount_paid + v_amt, customer_says_paid = false, confirmed_at = coalesce(confirmed_at, now()),
      status = case when v_amt >= v_due then 'paid' else 'part' end, paid_at = case when v_amt >= v_due then now() else paid_at end
    where id = v.id;
  else
    v_amt := 0;
  end if;
  -- the shop covers delivery: what it paid ShopDesk for the courier shows in its money out
  if v_amt > 0 and p.delivery_part > 0 and v.delivery_paid_by <> 'customer' then
    insert into public.money_out (shop_id, amount, kind, note) values (v.shop_id, p.delivery_part, 'transport', left('ShopDesk Delivery for ' || v_code, 80));
  end if;
  -- what the shop owed was kept from this sale: oldest debt first
  if v_amt > 0 and p.debt_part > 0 then
    v_left := p.debt_part;
    for d in select * from public.shop_debts where shop_id = p.shop_id and cleared_at is null order by id for update loop
      exit when v_left <= 0;
      v_take := least(v_left, d.amount - d.recovered);
      update public.shop_debts set recovered = recovered + v_take, cleared_at = case when recovered + v_take >= amount then now() end where id = d.id;
      v_left := v_left - v_take; v_kept := v_kept + v_take;
    end loop;
    if v_left > 0 then
      insert into public.audit_log (actor, action, shop_id, detail) values (null, 'debt_overkept', p.shop_id,
        left(v_code || ': ' || public.naira(v_left) || ' more than the shop owed was kept from its share (ref ' || p.reference || '). Send it to the shop.', 300));
    end if;
    if v_kept > 0 then
      perform public.shopdesk_says(p.shop_id, public.naira(v_kept) || ' was kept from your payment for ' || v_code || ' to cover a refund ShopDesk made for you. '
        || case when public.shop_debt_left(p.shop_id) > 0 then public.naira(public.shop_debt_left(p.shop_id)) || ' is still to come off your next sales.' else 'You owe nothing now.' end);
    end if;
  end if;

  -- paid twice, or for an order that can't come back: it goes back to the customer, and the shop owes back any share it got
  if v_amt < p.amount then
    v_refund := case when v_amt = 0 then v_got else p.amount - v_amt end;
    v_owed := case when v_amt = 0 then v_shop_got else least(v_shop_got, p.amount - v_amt) end;
    update public.online_payments set refund_amount = v_refund, refund_status = 'due' where reference = p.reference;
    if v_owed > 0 then
      insert into public.shop_debts (shop_id, amount, reason, reference) values (p.shop_id, v_owed,
        case when v.status = 'cancelled' then 'Payment refunded on cancelled order ' else 'Double payment refunded on ' end || v_code, p.reference);
      perform public.shopdesk_says(p.shop_id, 'A customer paid ' || case when v.status = 'cancelled' then 'for ' || v_code || ' after it was cancelled' else 'twice for ' || v_code end
        || '. ShopDesk refunded them, and ' || public.naira(v_owed) || ' of that payment had already reached you, so it will be kept from your next online sales.');
    end if;
    insert into public.audit_log (actor, action, shop_id, detail) values (null, 'online_overpaid', p.shop_id,
      left(v_code || ': ' || public.naira(v_got) || ' came in through ' || v_by || case when v.status = 'cancelled' then ' after the order was cancelled' else ' when it was already paid' end
        || '. Refunding ' || public.naira(v_refund) || case when v_owed > 0 then '; the shop owes back ' || public.naira(v_owed) else '' end || ' (ref ' || p.reference || ').', 300));
  end if;
  return jsonb_build_object('order_id', p.order_id, 'credited', v_amt, 'refund', v_refund, 'back', v_revived);
end $$;

-- Everything the money function needs to book the courier for a paid, packed order. budget: the delivery money ShopDesk
-- still has for it (paid for delivery, less what couriers have been paid). A courier that costs more is never booked.
create or replace function public.money_book_info(p_order bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); v_budget int;
begin
  if not public.delivery_on_for(v.shop_id) then raise exception 'ShopDesk Delivery isn''t on yet.'; end if;
  if v.delivery_by <> 'shopdesk' or v.delivery_quote is null then raise exception 'This order isn''t set up for ShopDesk Delivery.'; end if;
  if v.status <> 'paid' then raise exception 'Only paid orders can be booked.'; end if;
  if not exists (select 1 from public.online_payments where order_id = v.id and status = 'paid') then raise exception 'This order wasn''t paid online.'; end if;
  if exists (select 1 from public.order_items where order_id = v.id and not packed) then raise exception 'Tick every item as packed first.'; end if;
  if exists (select 1 from public.shipments where order_id = v.id) then raise exception 'This order is already booked.'; end if;
  v_budget := coalesce((select sum(delivery_part) from public.online_payments where order_id = v.id and status = 'paid'), 0) - v.courier_spent
    - coalesce((select sum(r.amount - r.shop_part) from public.refunds r where r.order_id = v.id), 0);
  if v_budget <= 0 then raise exception 'The delivery money for this order went on the courier that brought it back. Send it with your own rider.'; end if;
  return jsonb_build_object('quote', v.delivery_quote, 'info', public.money_quote_info_paid(v.id), 'budget', v_budget);
end $$;

-- Same as money_quote_info, for an order that's already paid (used to get fresh prices when the old ones have expired).
create or replace function public.money_quote_info_paid(p_order bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'order', jsonb_build_object('id', o.id, 'name', o.customer_name, 'phone', o.customer_phone, 'address', o.address, 'area', o.area,
      'lat', o.delivery_lat, 'lng', o.delivery_lng, 'email', (select email from auth.users where id = o.customer_id)),
    'shop', jsonb_build_object('id', s.id, 'name', s.name, 'phone', s.whatsapp, 'pickup_address', s.pickup_address, 'pickup_code', s.pickup_code,
      'sells', s.sells, 'email', (select email from auth.users where id = s.owner_id)),
    'items', (select jsonb_agg(jsonb_build_object('name', i.name, 'price', i.price, 'qty', i.qty) order by i.id) from public.order_items i where i.order_id = o.id),
    'margin', (select delivery_margin from public.settings where id = 1))
  from public.orders o join public.shops s on s.id = o.shop_id where o.id = p_order;
$$;

-- The courier is booked: save it, and the order goes out with the courier.
create or replace function public.money_save_shipment(p_order bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); v_eta timestamptz;
begin
  if v.status <> 'paid' then raise exception 'Only paid orders can be booked.'; end if;
  v_eta := least(greatest(coalesce((p->>'eta')::timestamptz, now() + interval '2 days'), now() + interval '1 hour'), now() + interval '14 days');
  insert into public.shipments (order_id, shop_id, sb_order, courier, status, tracking_url, tracking_code, cost, price)
  values (v.id, v.shop_id, p->>'sb_order', left(coalesce(p->>'courier', ''), 80), left(coalesce(p->>'status', 'pending'), 40),
    left(p->>'tracking_url', 300), left(p->>'tracking_code', 80), greatest(coalesce((p->>'cost')::int, 0), 0),
    coalesce((v.delivery_quote->>'price')::int, v.delivery_fee, 0));
  update public.orders set status = 'out', out_at = now(), rider_name = left(coalesce(p->>'courier', 'Courier'), 60),
    rider_phone = left(coalesce(p->>'courier_phone', ''), 20), deliver_by = v_eta, confirmed_at = coalesce(confirmed_at, now())
  where id = v.id;
end $$;

-- A status update from the courier service (the money function checked it came from Shipbubble).
create or replace function public.money_ship_update(p_sb_order text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare sh public.shipments; v public.orders; st text := lower(coalesce(p->>'status', '')); old_st text; s public.shops; c text; cu text; v_say text;
begin
  select status into old_st from public.shipments where sb_order = p_sb_order for update;
  update public.shipments set status = left(coalesce(nullif(st, ''), status), 40), steps = coalesce(p->'steps', steps),
    tracking_url = coalesce(left(p->>'tracking_url', 300), tracking_url), tracking_code = coalesce(left(p->>'tracking_code', 80), tracking_code),
    rider = coalesce(p->'rider', rider), updated_at = now()
  where sb_order = p_sb_order returning * into sh;
  if not found then return jsonb_build_object('found', false); end if;
  select * into v from public.orders where id = sh.order_id for update;
  select * into s from public.shops where id = v.shop_id;
  c := public.order_code(s.order_prefix, v.id);
  cu := '/o/' || v.public_token;
  perform set_config('shopdesk.system', 'on', true);
  if st in ('completed', 'delivered') and v.status = 'out' then
    update public.orders set status = 'delivered', done_at = now(), received_by = 'shop' where id = v.id;
  elsif st in ('cancelled', 'returned') and v.status = 'out' then
    -- a cancelled booking goes back into the courier wallet; one the courier brought back stays spent
    update public.orders set status = 'paid', out_at = null, deliver_by = null, rider_name = '', rider_phone = '', back_at = now(),
      courier_spent = greatest(courier_spent - case when st = 'cancelled' then sh.cost else 0 end, 0) where id = v.id;
    delete from public.shipments where order_id = v.id;
    perform public.notify(s.owner_id, v.id, 'delivery_cancelled', case when st = 'returned' then 'Courier sent it back' else 'Courier cancelled' end,
      sh.courier || case when st = 'returned' then ' couldn''t deliver ' else ' cancelled ' end || c
        || case when st = 'returned' then '. The delivery money went on that trip, so send it again with your own rider within 7 days, or the customer is refunded.'
           else '. Book again or use your own rider within 7 days, or the customer is refunded.' end, '/?order=' || v.id || '#orders');
    perform public.notify(v.customer_id, v.id, 'delivery_moved', s.name, c || ': the courier ' || case when st = 'returned' then 'couldn''t deliver it' else 'cancelled' end
      || '. The shop is sending it again.', cu);
  elsif st is distinct from old_st and v.status = 'out' then
    v_say := case
      when st = 'rider_assigned' and old_st in ('pending', 'confirmed') then 'a rider is on the way to pick it up from the shop.'
      when st = 'picked_up' and coalesce(old_st, '') not in ('in_transit', 'out_for_delivery') then 'picked up from the shop. It''s on its way to you.'
      when st = 'in_transit' and old_st in ('pending', 'confirmed', 'rider_assigned') then 'picked up from the shop. It''s on its way to you.'
      when st = 'out_for_delivery' then 'out for delivery. Keep your phone close: the rider will call.'
    end;
    if v_say is not null then perform public.notify(v.customer_id, v.id, 'courier', s.name, c || ': ' || v_say, cu); end if;
  end if;
  return jsonb_build_object('found', true, 'status', st);
end $$;

-- The fee added on top so that what's left after the gateway's charges is p_base (naira). Rounded up.
--   Paystack: 1.5% + ₦100, the ₦100 waived under ₦2,500, at most ₦2,000.
--   Flutterwave: 2% of the total, at most ₦2,000, plus 7.5% VAT on it (2.15%, at most ₦2,150), plus ₦50 stamp duty from
--   ₦10,000, so at most ₦2,200.
-- The higher of the two is taken. When that fee takes the total past ₦2,500 or ₦10,000, the other gateway's charge for the
-- new total is used, so it is worked out again until it settles (at most three rounds).
create or replace function public.online_fee(p_base int) returns int
language plpgsql immutable set search_path = public as $$
declare b numeric := coalesce(p_base, 0); f int := 0; ps int; fw int;
begin
  if b <= 0 then return 0; end if;
  for i in 1..3 loop
    ps := case when b + f < 2500 and ceil(b * 1000 / 985) < 2500 then ceil(b * 1000 / 985)::int - p_base
      else least(ceil((b + 100) * 1000 / 985)::int - p_base, 2000) end;
    fw := case when b + f < 10000 and ceil(b * 10000 / 9785) < 10000 then ceil(b * 10000 / 9785)::int - p_base
      when ceil((b + 50) * 10000 / 9785) <= 100000 then ceil((b + 50) * 10000 / 9785)::int - p_base
      else 2200 end;
    f := greatest(ps, fw);
  end loop;
  return f;
end $$;

-- ---------- more ways to pay online: Monnify and Flutterwave beside Paystack ----------
-- Which gateways customers can pick from (Admin switches them on once their keys are in). A test shop sees them all.
alter table public.settings add column if not exists pay_gateways text[] not null default '{paystack}';
alter table public.settings drop constraint if exists settings_pay_gateways_check;
alter table public.settings add constraint settings_pay_gateways_check
  check (pay_gateways <@ array['paystack', 'monnify', 'flutterwave']::text[] and cardinality(pay_gateways) >= 1);
-- which gateway took each online payment
alter table public.online_payments add column if not exists provider text not null default 'paystack';
alter table public.online_payments drop constraint if exists online_payments_provider_check;
alter table public.online_payments add constraint online_payments_provider_check check (provider in ('paystack', 'monnify', 'flutterwave'));
-- Each shop's payout account at Monnify and Flutterwave (its own bank account): the shop's share of every payment goes
-- straight there, like a Paystack subaccount (those stay on shops.paystack_subaccount). for_account: the bank and number it
-- was made for, so a new bank account gets a new one.
create table if not exists public.shop_payouts (
  shop_id uuid not null references public.shops(id) on delete cascade,
  provider text not null check (provider in ('monnify', 'flutterwave')),
  code text not null check (char_length(code) between 3 and 80),
  for_account text not null,
  updated_at timestamptz not null default now(),
  primary key (shop_id, provider)
);
alter table public.shop_payouts enable row level security;
revoke all on public.shop_payouts from anon, authenticated;

-- The order page: can it be paid online (and the card fee the customer pays on top), and how its ShopDesk Delivery is going.
create or replace function public.order_money(p_token uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'online', (st.online_pay_on or s.pay_test) and s.status = 'active' and s.bank <> 'Other bank' and s.account_number ~ '^[0-9]{10}$'
      and o.status in ('awaiting', 'part') and not (o.mode = 'delivery' and o.delivery_paid_by = 'customer' and o.delivery_fee is null),
    'fee', case when st.paystack_fee_by = 'customer' then public.online_fee(st.online_service_fee +
      o.items_total + case when o.delivery_paid_by = 'customer' then coalesce(o.delivery_fee, 0) else 0 end - o.amount_paid) else 0 end,
    'service', st.online_service_fee,
    -- the gateways the customer can pick from
    'gateways', case when s.pay_test then array['paystack', 'monnify', 'flutterwave'] else st.pay_gateways end,
    -- a ShopDesk Delivery order is paid online only; wait: the shop hasn't picked the courier yet
    'online_only', o.delivery_by = 'shopdesk',
    'wait', (st.delivery_on or s.pay_test) and o.mode = 'delivery' and o.delivery_by <> 'shopdesk' and o.confirmed_at is null and o.status = 'awaiting',
    'delivery_by', o.delivery_by,
    'courier', o.delivery_quote->>'name',
    'shipment', (select jsonb_build_object('courier', sh.courier, 'status', sh.status, 'tracking_url', sh.tracking_url, 'tracking_code', sh.tracking_code,
        'steps', sh.steps, 'rider', sh.rider) from public.shipments sh where sh.order_id = o.id))
  from public.orders o join public.shops s on s.id = o.shop_id cross join public.settings st where o.public_token = p_token and st.id = 1;
$$;

-- Admin > Payments & delivery.
create or replace function public.admin_money() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return jsonb_build_object(
    'settings', (select jsonb_build_object('online_pay_on', online_pay_on, 'delivery_on', delivery_on, 'delivery_margin', delivery_margin,
      'paystack_fee_by', paystack_fee_by, 'online_service_fee', online_service_fee, 'pay_gateways', pay_gateways) from public.settings where id = 1),
    'online', (select jsonb_build_object('count', count(*), 'amount', coalesce(sum(amount), 0), 'delivery', coalesce(sum(delivery_part), 0), 'fees', coalesce(sum(fee), 0), 'service', coalesce(sum(service), 0),
        'by_gateway', coalesce((select jsonb_object_agg(provider, n) from (select provider, count(*) n from public.online_payments where status = 'paid' group by provider) g), '{}'::jsonb))
      from public.online_payments where status = 'paid'),
    'shipments', coalesce((select jsonb_agg(x order by x.created_at desc) from (
      select sh.order_id, sh.created_at, sh.courier, sh.status, sh.cost, sh.price, sh.tracking_url,
        s.name as shop, s.id as shop_id, public.order_code(s.order_prefix, sh.order_id) as code
      from public.shipments sh join public.shops s on s.id = sh.shop_id order by sh.created_at desc limit 200) x), '[]'::jsonb));
end $$;

-- Admin marks a shop as a test shop for paying online, or takes the mark off. Logged.
create or replace function public.admin_set_pay_test(p_shop uuid, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  update public.shops set pay_test = p_on where id = p_shop;
  if not found then raise exception 'Shop not found.'; end if;
  insert into public.audit_log (actor, action, shop_id, detail)
  values (auth.uid(), 'pay_test', p_shop, case when p_on then 'marked as a test shop for paying online' else 'no longer a test shop' end);
end $$;

revoke all on function public.money_switches(text), public.money_quote_info(bigint), public.money_save_quotes(bigint, jsonb), public.money_pick_quote(bigint, text, text),
  public.money_start(bigint, text, text), public.money_start_payment(uuid, text), public.money_paid(text, bigint), public.money_book_info(bigint),
  public.money_quote_info_paid(bigint), public.money_save_shipment(bigint, jsonb), public.money_ship_update(text, jsonb), public.order_money(uuid),
  public.admin_money(), public.admin_set_pay_test(uuid, boolean), public.shops_pickup_reset(), public.online_fee(int) from public, anon, authenticated;
grant execute on function public.money_switches(text), public.order_money(uuid) to anon, authenticated;
grant execute on function public.admin_money(), public.admin_set_pay_test(uuid, boolean) to authenticated;

-- ---------- Live tracking: the shop's own rider shares their phone's location while delivering ----------
-- The shop sends its rider a private link (/r/<rider link>). While that page is open and sharing, the rider's position is
-- kept here (only the latest one), and the customer and the shop see it on a map on the order. Positions are for orders on
-- their way only, and old ones are removed after a day.
alter table public.orders add column if not exists rider_token uuid unique;
create table if not exists public.rider_spots (
  order_id bigint primary key references public.orders(id) on delete cascade,
  lat double precision not null check (lat between -90 and 90),
  lng double precision not null check (lng between -180 and 180),
  accuracy real,
  at timestamptz not null default now()
);
alter table public.rider_spots enable row level security;
revoke all on public.rider_spots from anon, authenticated;

-- The shop gets the rider link for an order that's with its own rider.
create or replace function public.rider_link(p_order bigint) returns uuid
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); t uuid;
begin
  if v.mode <> 'delivery' or v.delivery_by = 'shopdesk' then raise exception 'This order isn''t with your own rider.'; end if;
  if v.status <> 'out' then raise exception 'Hand it to your rider first.'; end if;
  t := coalesce(v.rider_token, gen_random_uuid());
  update public.orders set rider_token = t where id = v.id;
  return t;
end $$;

-- The rider's page: where it's going and who to call, while it's on its way.
create or replace function public.rider_job(p_token uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select case when o.status <> 'out' then jsonb_build_object('done', true, 'status', o.status, 'shop', s.name)
    else jsonb_build_object('done', false, 'code', public.order_code(s.order_prefix, o.id), 'shop', s.name,
      'customer', split_part(o.customer_name, ' ', 1), 'phone', o.customer_phone, 'address', o.address, 'area', o.area,
      'lat', o.delivery_lat, 'lng', o.delivery_lng, 'deliver_by', o.deliver_by, 'rider', o.rider_name,
      'shared_at', (select at from public.rider_spots sp where sp.order_id = o.id)) end
  from public.orders o join public.shops s on s.id = o.shop_id
  where o.rider_token = p_token and o.mode = 'delivery';
$$;

-- The rider's phone sends where it is (every few seconds while the page is open).
create or replace function public.rider_ping(p_token uuid, p_lat double precision, p_lng double precision, p_accuracy real default null) returns boolean
language plpgsql security definer set search_path = public as $$
declare v public.orders;
begin
  select * into v from public.orders where rider_token = p_token;
  if not found or v.status <> 'out' then return false; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'Bad location.'; end if;
  insert into public.rider_spots (order_id, lat, lng, accuracy, at) values (v.id, p_lat, p_lng, least(greatest(p_accuracy, 0), 100000), now())
  on conflict (order_id) do update set lat = excluded.lat, lng = excluded.lng, accuracy = excluded.accuracy, at = excluded.at
    where public.rider_spots.at < now() - interval '3 seconds';
  if random() < 0.02 then delete from public.rider_spots where at < now() - interval '1 day'; end if;
  return true;
end $$;

-- Where the rider is now, for the customer (by order link) or the shop (by order), while it's on its way and fresh (30 minutes).
create or replace function public.order_live(p_token uuid default null, p_order bigint default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v public.orders; sp public.rider_spots;
begin
  if p_token is not null then select * into v from public.orders where public_token = p_token;
  else select * into v from public.orders where id = p_order and shop_id = public.my_shop_id(); end if;
  if not found or v.status <> 'out' or v.mode <> 'delivery' then return null; end if;
  select * into sp from public.rider_spots where order_id = v.id and at > now() - interval '30 minutes';
  if not found then return jsonb_build_object('sharing', false, 'link', v.rider_token is not null); end if;
  return jsonb_build_object('sharing', true, 'link', true, 'lat', sp.lat, 'lng', sp.lng, 'accuracy', sp.accuracy, 'at', sp.at, 'rider', v.rider_name);
end $$;

revoke all on function public.rider_link(bigint), public.rider_job(uuid), public.rider_ping(uuid, double precision, double precision, real),
  public.order_live(uuid, bigint) from public, anon, authenticated;
grant execute on function public.rider_job(uuid), public.rider_ping(uuid, double precision, double precision, real), public.order_live(uuid, bigint) to anon, authenticated;
grant execute on function public.rider_link(bigint) to authenticated;

-- ---------- Visitors: shops hear when someone looks at their shop ----------
-- One row per person per shop per day (a random id kept on the visitor's phone, or their account when signed in); the
-- shop owner's own visits don't count. Kept for 90 days.
create table if not exists public.shop_visits (
  shop_id uuid not null references public.shops(id) on delete cascade,
  visitor text not null check (char_length(visitor) between 8 and 64),
  day date not null default ((now() at time zone 'Africa/Lagos')::date),
  at timestamptz not null default now(),
  primary key (shop_id, visitor, day)
);
alter table public.shop_visits enable row level security;
revoke all on public.shop_visits from anon, authenticated;

-- Someone opened a shop's page. The shop hears "Someone is looking at your shop" at most once every 2 hours, from 7am to
-- 10pm. Returns true when the shop was told (the page then asks the push sender to send it). p_hour stands in for the
-- Lagos hour, for tests.
create or replace function public.note_visit(p_slug text, p_visitor text, p_hour int default null) returns boolean
language plpgsql security definer set search_path = public as $$
declare s public.shops; n int; h int := coalesce(p_hour, extract(hour from now() at time zone 'Africa/Lagos')::int);
begin
  select * into s from public.shops where slug = lower(p_slug);
  if not found or s.status <> 'active' or s.owner_id = auth.uid() then return false; end if;
  if auth.uid() is null and (p_visitor is null or char_length(p_visitor) not between 8 and 64) then return false; end if;
  insert into public.shop_visits (shop_id, visitor) values (s.id, coalesce(auth.uid()::text, p_visitor)) on conflict do nothing;
  if not found then return false; end if;
  if random() < 0.01 then delete from public.shop_visits where day < current_date - 90; end if;
  if h not between 7 and 21
    or exists (select 1 from public.notifications where user_id = s.owner_id and kind = 'visit' and created_at > now() - interval '2 hours') then
    return false;
  end if;
  select count(*) into n from public.shop_visits where shop_id = s.id and day = (now() at time zone 'Africa/Lagos')::date;
  perform public.notify(s.owner_id, null, 'visit', 'Someone is looking at your shop',
    case when n = 1 then 'Your first visitor today.' else n || ' people have visited today.' end, '/#sales');
  return true;
end $$;

-- The shop's own visitor numbers, for the Sales tab.
create or replace function public.my_visits() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'today', count(*) filter (where v.day = (now() at time zone 'Africa/Lagos')::date),
    'week', count(*) filter (where v.day > (now() at time zone 'Africa/Lagos')::date - 7))
  from public.shop_visits v where v.shop_id = public.my_shop_id();
$$;

revoke all on function public.note_visit(text, text, int), public.my_visits() from public, anon, authenticated;
grant execute on function public.note_visit(text, text, int) to anon, authenticated;
grant execute on function public.my_visits() to authenticated;

-- ---------- The ShopDesk chat ----------
-- One chat per shop, between the shop and ShopDesk. ShopDesk's messages never show who wrote them; admin_id is kept for
-- your own records only. read_at is when the other side read it. Nobody can edit or delete a message.
create table if not exists public.shop_messages (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  sender text not null check (sender in ('shop', 'shopdesk')),
  admin_id uuid references auth.users(id) on delete set null,
  body text not null default '' check (char_length(body) <= 2000),
  photo text check (char_length(photo) <= 200),
  read_at timestamptz,
  created_at timestamptz not null default now()
);
alter table public.shop_messages add column if not exists video text check (char_length(video) <= 200);
alter table public.shop_messages drop constraint if exists shop_messages_check;
alter table public.shop_messages drop constraint if exists shop_messages_has_content;
alter table public.shop_messages add constraint shop_messages_has_content
  check (char_length(body) > 0 or photo is not null or video is not null);
create index if not exists shop_messages_shop on public.shop_messages (shop_id, id);
alter table public.shop_messages enable row level security;
revoke all on public.shop_messages from anon, authenticated;

create or replace function public.shop_message_json(m public.shop_messages) returns jsonb
language sql immutable as $$
  select jsonb_build_object('id', m.id, 'sender', m.sender, 'body', m.body, 'photo', m.photo, 'video', m.video, 'created_at', m.created_at);
$$;

-- What a message says in an alert or a list: its words, or Photo / Video.
create or replace function public.shop_message_text(b text, p_photo text, p_video text) returns text
language sql immutable as $$
  select case when coalesce(b, '') <> '' then b when p_video is not null then 'Video' else 'Photo' end;
$$;

-- A photo or video in a shop's chat must be in that shop's folder.
create or replace function public.shop_media_ok(p_shop uuid, p_photo text, p_video text) returns boolean
language sql immutable as $$
  select (p_photo is null or p_photo ~ ('^shop-' || p_shop || '/m-[0-9a-f-]{36}\.jpg$'))
     and (p_video is null or p_video ~ ('^shop-' || p_shop || '/m-[0-9a-f-]{36}\.(mp4|mov|webm|3gp|mkv)$'));
$$;

-- Chat videos (private): chat-videos/shop-<shop id>/m-....mp4, up to 50 MB. Only the shop and you can add and see them.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('chat-videos', 'chat-videos', false, 52428800,
  array['video/mp4', 'video/quicktime', 'video/webm', 'video/3gpp', 'video/x-matroska'])
  on conflict (id) do update set file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
drop policy if exists chat_videos_insert on storage.objects;
create policy chat_videos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'chat-videos' and name like 'shop-%' and public.order_photo_access(name, true));
drop policy if exists chat_videos_read on storage.objects;
create policy chat_videos_read on storage.objects for select to authenticated
  using (bucket_id = 'chat-videos' and name like 'shop-%' and public.order_photo_access(name, false));
drop policy if exists chat_videos_admin_delete on storage.objects;
create policy chat_videos_admin_delete on storage.objects for delete to authenticated
  using (bucket_id = 'chat-videos' and public.is_admin());


-- ShopDesk writes to a shop (from Admin, and when a shop is approved, not approved, suspended, closed or reopened).
-- The shop hears it as "ShopDesk".
create or replace function public.shopdesk_says(p_shop uuid, p_body text, p_photo text default null, p_video text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.shops; m public.shop_messages; b text := left(trim(coalesce(p_body, '')), 2000);
begin
  select * into s from public.shops where id = p_shop;
  if not found then raise exception 'Shop not found.'; end if;
  if b = '' and p_photo is null and p_video is null then raise exception 'Write a message.'; end if;
  if not public.shop_media_ok(s.id, p_photo, p_video) then raise exception 'That file can''t be sent. Try again.'; end if;
  insert into public.shop_messages (shop_id, sender, admin_id, body, photo, video) values (s.id, 'shopdesk', auth.uid(), b, p_photo, p_video) returning * into m;
  perform public.notify(s.owner_id, null, 'shopdesk', 'ShopDesk', public.shop_message_text(b, p_photo, p_video), '/?shopdesk=1#shop');
  return public.shop_message_json(m);
end $$;
revoke all on function public.shopdesk_says(uuid, text, text, text) from public, anon, authenticated;

-- The shop: its chat with ShopDesk (oldest first). Opening it marks ShopDesk's messages and their alerts read.
create or replace function public.shopdesk_thread() returns jsonb
language plpgsql security definer set search_path = public as $$
declare sid uuid := public.my_shop_id(); out jsonb;
begin
  if sid is null then raise exception 'Set up your shop first.'; end if;
  update public.shop_messages set read_at = now() where shop_id = sid and sender = 'shopdesk' and read_at is null;
  update public.notifications set read_at = now() where user_id = auth.uid() and kind = 'shopdesk' and read_at is null;
  select coalesce(jsonb_agg(public.shop_message_json(m) order by m.id), '[]'::jsonb) into out
  from (select * from public.shop_messages where shop_id = sid order by id desc limit 300) m;
  return out;
end $$;

-- The shop: how many ShopDesk messages it hasn't read.
create or replace function public.shopdesk_unread() returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from public.shop_messages where shop_id = public.my_shop_id() and sender = 'shopdesk' and read_at is null;
$$;

-- The shop writes to ShopDesk (any time, also while waiting for approval or suspended). You hear about it in Admin.
create or replace function public.shopdesk_send(p_body text, p_photo text default null, p_video text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.shops; m public.shop_messages; b text := left(trim(coalesce(p_body, '')), 2000);
begin
  select * into s from public.shops where id = public.my_shop_id();
  if not found then raise exception 'Set up your shop first.'; end if;
  if b = '' and p_photo is null and p_video is null then raise exception 'Write a message.'; end if;
  if not public.shop_media_ok(s.id, p_photo, p_video) then raise exception 'That file can''t be sent. Try again.'; end if;
  if (select count(*) from public.shop_messages where shop_id = s.id and sender = 'shop' and created_at > now() - interval '1 minute') >= 20 then
    raise exception 'Slow down a little.'; end if;
  insert into public.shop_messages (shop_id, sender, body, photo, video) values (s.id, 'shop', b, p_photo, p_video) returning * into m;
  perform public.notify_admins('admin_message', s.name, public.shop_message_text(b, p_photo, p_video), '/admin#messages');
  return public.shop_message_json(m);
end $$;

-- Admin: every shop's chat with ShopDesk, the newest first, with what the shop wrote that you haven't read.
create or replace function public.admin_shop_threads() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((
    select jsonb_agg(t order by t->>'at' desc) from (
      select jsonb_build_object('shop_id', s.id, 'name', s.name, 'slug', s.slug, 'status', s.status,
        'last', public.shop_message_text(l.body, l.photo, l.video), 'from', l.sender, 'at', l.created_at,
        'unread', (select count(*) from public.shop_messages u where u.shop_id = s.id and u.sender = 'shop' and u.read_at is null)) t
      from public.shops s
      join lateral (select * from public.shop_messages x where x.shop_id = s.id order by x.id desc limit 1) l on true
    ) z), '[]'::jsonb);
end $$;

-- Admin: one shop's chat (oldest first). Opening it marks the shop's messages read.
create or replace function public.admin_shop_thread(p_shop uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.shops; out jsonb;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into s from public.shops where id = p_shop;
  if not found then raise exception 'Shop not found.'; end if;
  update public.shop_messages set read_at = now() where shop_id = s.id and sender = 'shop' and read_at is null;
  select coalesce(jsonb_agg(public.shop_message_json(m) order by m.id), '[]'::jsonb) into out
  from (select * from public.shop_messages where shop_id = s.id order by id desc limit 300) m;
  return jsonb_build_object('shop', jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'status', s.status), 'messages', out);
end $$;

-- Admin: write to a shop. It shows as "ShopDesk".
create or replace function public.admin_shop_send(p_shop uuid, p_body text, p_photo text default null, p_video text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return public.shopdesk_says(p_shop, p_body, p_photo, p_video);
end $$;



revoke all on function public.shopdesk_thread(), public.shopdesk_unread(), public.shopdesk_send(text, text, text),
  public.admin_shop_threads(), public.admin_shop_thread(uuid), public.admin_shop_send(uuid, text, text, text) from public, anon;
grant execute on function public.shopdesk_thread(), public.shopdesk_unread(), public.shopdesk_send(text, text, text),
  public.admin_shop_threads(), public.admin_shop_thread(uuid), public.admin_shop_send(uuid, text, text, text) to authenticated;

-- ---------- Coming soon: "I want this" ----------
-- Shops tap "I want this" on a feature that isn't on yet. You see how many did; when you switch it on, they hear.
create table if not exists public.feature_wants (
  shop_id uuid not null references public.shops(id) on delete cascade,
  feature text not null check (feature in ('pay_online', 'delivery')),
  created_at timestamptz not null default now(),
  primary key (shop_id, feature)
);
alter table public.feature_wants enable row level security;
revoke all on public.feature_wants from anon, authenticated;

create or replace function public.want_feature(p_feature text) returns void
language plpgsql security definer set search_path = public as $$
declare sid uuid := public.my_shop_id();
begin
  if sid is null then raise exception 'Set up your shop first.'; end if;
  if p_feature not in ('pay_online', 'delivery') then raise exception 'Unknown feature.'; end if;
  insert into public.feature_wants (shop_id, feature) values (sid, p_feature) on conflict do nothing;
end $$;

create or replace function public.my_feature_wants() returns text[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(feature order by feature), '{}') from public.feature_wants where shop_id = public.my_shop_id();
$$;

create or replace function public.admin_feature_wants() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return jsonb_build_object(
    'pay_online', (select count(*) from public.feature_wants where feature = 'pay_online'),
    'delivery', (select count(*) from public.feature_wants where feature = 'delivery'));
end $$;

revoke all on function public.want_feature(text), public.my_feature_wants(), public.admin_feature_wants() from public, anon;
grant execute on function public.want_feature(text), public.my_feature_wants(), public.admin_feature_wants() to authenticated;

-- Switching Pay online or ShopDesk Delivery on tells every shop that asked for it.
create or replace function public.settings_features_on() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.online_pay_on and not old.online_pay_on then
    perform public.notify(s.owner_id, null, 'feature', 'Pay online is here', 'Your customers can pay you online now. See the Shop tab.', '/#shop')
    from public.feature_wants w join public.shops s on s.id = w.shop_id where w.feature = 'pay_online';
  end if;
  if new.delivery_on and not old.delivery_on then
    perform public.notify(s.owner_id, null, 'feature', 'ShopDesk Delivery is here', 'Add your pickup address in the Shop tab, and we send couriers to your door.', '/#shop')
    from public.feature_wants w join public.shops s on s.id = w.shop_id where w.feature = 'delivery';
  end if;
  return new;
end $$;
revoke all on function public.settings_features_on() from public, anon, authenticated;
drop trigger if exists settings_features_on on public.settings;
create trigger settings_features_on after update of online_pay_on, delivery_on on public.settings
  for each row execute function public.settings_features_on();

-- ---------- note for the shop, discount codes, sale banner, receipt emails, pay links (the functions) ----------
-- At checkout: does this code work here, and what does it take off? (place_order checks it again on the real prices.)
create or replace function public.check_coupon(p_slug text, p_code text, p_total int) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s public.shops; c public.coupons;
begin
  if auth.uid() is null then raise exception 'Sign in to use a code.'; end if;
  select * into s from public.shops where slug = lower(p_slug);
  if not found then raise exception 'Shop not found.'; end if;
  c := public.coupon_for(s.id, p_code, greatest(coalesce(p_total, 0), 0), auth.uid());
  return jsonb_build_object('code', c.code, 'kind', c.kind, 'value', c.value, 'min_total', c.min_total,
    'discount', public.coupon_discount(c, greatest(coalesce(p_total, 0), 0)));
end $$;

-- The shop's codes, with how many orders used each and how much they took off.
create or replace function public.shop_coupons() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'kind', c.kind, 'value', c.value, 'min_total', c.min_total,
      'ends_on', c.ends_on, 'max_uses', c.max_uses, 'active', c.active,
      'ended', c.ends_on is not null and c.ends_on < (now() at time zone 'Africa/Lagos')::date,
      'uses', (select count(*) from public.orders o where o.coupon_id = c.id and o.status <> 'cancelled'),
      'off', (select coalesce(sum(o.discount), 0) from public.orders o where o.coupon_id = c.id and o.status <> 'cancelled'))
    order by c.created_at desc), '[]'::jsonb)
  from public.coupons c join public.shops s on s.id = c.shop_id where s.owner_id = auth.uid();
$$;

-- Make a code (p_id null) or change one. Codes are letters and numbers, kept in capitals.
create or replace function public.save_coupon(p_id bigint, p_code text, p_kind text, p_value int, p_min int, p_ends date, p_max int, p_active boolean)
returns bigint language plpgsql security definer set search_path = public as $$
declare s public.shops; v_code text := upper(regexp_replace(coalesce(p_code, ''), '\s', '', 'g')); v_id bigint;
begin
  select * into s from public.shops where owner_id = auth.uid();
  if not found then raise exception 'Only shops can make discount codes.'; end if;
  if v_code !~ '^[A-Z0-9]{3,20}$' then raise exception 'A code needs 3 to 20 letters or numbers, with no spaces.'; end if;
  if p_kind not in ('percent', 'amount') then raise exception 'Choose a percentage or an amount off.'; end if;
  if p_kind = 'percent' and (p_value is null or p_value not between 1 and 90) then raise exception 'The percentage needs to be from 1 to 90.'; end if;
  if p_kind = 'amount' and (p_value is null or p_value not between 50 and 10000000) then raise exception 'The amount off needs to be ₦50 or more.'; end if;
  if coalesce(p_min, 0) not between 0 and 100000000 then raise exception 'Check the minimum order.'; end if;
  if p_max is not null and p_max not between 1 and 100000 then raise exception 'Uses need to be 1 or more, or left empty for no limit.'; end if;
  if p_ends is not null and p_ends < (now() at time zone 'Africa/Lagos')::date then raise exception 'The end date has already passed.'; end if;
  if p_id is null then
    if (select count(*) from public.coupons where shop_id = s.id) >= 50 then raise exception 'You can have up to 50 codes. Delete an old one first.'; end if;
    insert into public.coupons (shop_id, code, kind, value, min_total, ends_on, max_uses, active)
    values (s.id, v_code, p_kind, p_value, coalesce(p_min, 0), p_ends, p_max, coalesce(p_active, true)) returning id into v_id;
  else
    update public.coupons set code = v_code, kind = p_kind, value = p_value, min_total = coalesce(p_min, 0), ends_on = p_ends, max_uses = p_max,
      active = coalesce(p_active, true)
    where id = p_id and shop_id = s.id returning id into v_id;
    if v_id is null then raise exception 'Code not found.'; end if;
  end if;
  return v_id;
exception when unique_violation then
  raise exception 'You already have a code called %.', v_code;
end $$;

create or replace function public.delete_coupon(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from public.coupons c using public.shops s where c.id = p_id and s.id = c.shop_id and s.owner_id = auth.uid();
  if not found then raise exception 'Code not found.'; end if;
end $$;

-- The bits of an order that came with these: the note, the code and what it took off, and (for the customer, while
-- something is left to pay) the pay link to send to someone else.
create or replace function public.order_extras(p_token uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('note', o.note, 'discount', o.discount, 'coupon', o.coupon_code,
    'pay_token', case when o.customer_id = auth.uid() and o.status in ('awaiting', 'part') then o.pay_token end)
  from public.orders o where o.public_token = p_token;
$$;

-- The pay link page: the shop, the items and what's left to pay. No customer details.
create or replace function public.get_pay_link(p_pay uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('code', public.order_code(s.order_prefix, o.id), 'status', o.status, 'mode', o.mode,
    'shop', jsonb_build_object('name', s.name, 'slug', s.slug, 'bank', s.bank, 'account_number', s.account_number, 'account_name', s.account_name),
    'items', (select jsonb_agg(jsonb_build_object('name', i.name, 'qty', i.qty, 'price', i.price) order by i.id) from public.order_items i where i.order_id = o.id),
    'discount', o.discount, 'coupon', o.coupon_code,
    'delivery_fee', case when o.delivery_paid_by = 'customer' then o.delivery_fee end,
    'fee_pending', o.mode = 'delivery' and o.delivery_paid_by = 'customer' and o.delivery_fee is null,
    'to_pay', o.items_total + case when o.delivery_paid_by = 'customer' then coalesce(o.delivery_fee, 0) else 0 end,
    'amount_paid', o.amount_paid,
    'online', (st.online_pay_on or s.pay_test) and s.status = 'active' and s.bank <> 'Other bank' and s.account_number ~ '^[0-9]{10}$'
      and o.status in ('awaiting', 'part') and not (o.mode = 'delivery' and o.delivery_paid_by = 'customer' and o.delivery_fee is null),
    'online_only', o.delivery_by = 'shopdesk',
    'fee', case when st.paystack_fee_by = 'customer' then public.online_fee(st.online_service_fee +
      o.items_total + case when o.delivery_paid_by = 'customer' then coalesce(o.delivery_fee, 0) else 0 end - o.amount_paid) else 0 end,
    'service', st.online_service_fee,
    'gateways', case when s.pay_test then array['paystack', 'monnify', 'flutterwave'] else st.pay_gateways end,
    'test', s.pay_test)
  from public.orders o join public.shops s on s.id = o.shop_id cross join public.settings st where o.pay_token = p_pay and st.id = 1;
$$;

-- Checkout: can this shop be paid online, and what a customer paying online pays on top, so checkout shows one total.
create or replace function public.checkout_pay(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'online', (st.online_pay_on or s.pay_test) and s.status = 'active' and s.bank <> 'Other bank' and s.account_number ~ '^[0-9]{10}$',
    'service', st.online_service_fee,
    'fee_by', st.paystack_fee_by)
  from public.shops s cross join public.settings st where s.slug = p_slug and st.id = 1;
$$;
revoke all on function public.checkout_pay(text) from public;
grant execute on function public.checkout_pay(text) to anon, authenticated;

-- Someone else pays with the pay link. If they're signed in (p_payer), Paystack's receipt goes to their account email;
-- otherwise to a ShopDesk address (never to the customer: the receipt shows the payer's card).
create or replace function public.money_start_link_payment(p_pay uuid, p_ref text, p_payer uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_email text;
begin
  select id into v_id from public.orders where pay_token = p_pay;
  if not found then raise exception 'This pay link isn''t right. Ask for a new one.'; end if;
  select email into v_email from auth.users where id = p_payer;
  return public.money_start(v_id, p_ref, coalesce(v_email, 'paid' || v_id || '@shopdesk.com.ng'));
end $$;

-- Receipt emails: what the email needs about the order.
create or replace function public.receipt_json(p_id bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', r.id, 'kind', r.kind, 'email', u.email, 'name', o.customer_name, 'shop', s.name, 'slug', s.slug,
    'code', public.order_code(s.order_prefix, o.id), 'token', o.public_token, 'status', o.status, 'mode', o.mode, 'address', o.address, 'note', o.note,
    'items', (select jsonb_agg(jsonb_build_object('name', i.name, 'qty', i.qty, 'price', i.price) order by i.id) from public.order_items i where i.order_id = o.id),
    'discount', o.discount, 'coupon', o.coupon_code, 'delivery_fee', o.delivery_fee, 'delivery_paid_by', o.delivery_paid_by,
    'to_pay', o.items_total + case when o.delivery_paid_by = 'customer' then coalesce(o.delivery_fee, 0) else 0 end, 'amount_paid', o.amount_paid,
    'fee_pending', o.mode = 'delivery' and o.delivery_paid_by = 'customer' and o.delivery_fee is null,
    'online_only', o.delivery_by = 'shopdesk', 'pay_by', o.created_at + interval '48 hours',
    'bank', s.bank, 'account_number', s.account_number, 'account_name', s.account_name, 'at', o.created_at, 'paid_at', o.paid_at)
  from public.receipt_emails r join public.orders o on o.id = r.order_id join public.shops s on s.id = o.shop_id
  left join auth.users u on u.id = o.customer_id
  where r.id = p_id;
$$;

-- The push function takes up to p_limit receipts to send (each one tried up to 5 times, for 2 days).
create or replace function public.receipt_claim(p_limit int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ids bigint[];
begin
  select array_agg(id) into ids from (
    select id from public.receipt_emails where sent_at is null and tries < 5 and created_at > now() - interval '2 days'
    order by id limit greatest(1, least(coalesce(p_limit, 20), 50)) for update skip locked) x;
  if ids is null then return '[]'::jsonb; end if;
  update public.receipt_emails set sent_at = now(), tries = tries + 1 where id = any(ids);
  return (select coalesce(jsonb_agg(public.receipt_json(r.id) order by r.id), '[]'::jsonb) from public.receipt_emails r where r.id = any(ids));
end $$;

-- Sending failed for a reason that may pass (the mail server was down): try again on the next run.
create or replace function public.receipt_unclaim(p_ids bigint[]) returns void
language sql security definer set search_path = public as $$
  update public.receipt_emails set sent_at = null where id = any(p_ids);
$$;

-- The order is paid in full: queue the "payment confirmed" email.
create or replace function public.orders_receipt() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'paid' and old.status is distinct from 'paid' and new.customer_id is not null then
    insert into public.receipt_emails (order_id, kind) values (new.id, 'paid') on conflict do nothing;
  end if;
  return new;
end $$;
drop trigger if exists orders_receipt on public.orders;
create trigger orders_receipt after update of status on public.orders for each row execute function public.orders_receipt();

revoke all on function public.check_coupon(text, text, int), public.shop_coupons(),
  public.save_coupon(bigint, text, text, int, int, date, int, boolean), public.delete_coupon(bigint), public.order_extras(uuid),
  public.get_pay_link(uuid), public.money_start_link_payment(uuid, text, uuid), public.receipt_json(bigint), public.receipt_claim(int),
  public.receipt_unclaim(bigint[]), public.orders_receipt() from public, anon, authenticated;
grant execute on function public.check_coupon(text, text, int), public.shop_coupons(),
  public.save_coupon(bigint, text, text, int, int, date, int, boolean), public.delete_coupon(bigint) to authenticated;
grant execute on function public.order_extras(uuid), public.get_pay_link(uuid) to anon, authenticated;

-- ---------- shop news: announcements and following ----------
-- A shop announces a new product, a sale, Black Friday or a restock to its followers and past customers (unless they
-- unfollowed), as a phone alert, on its page and in "From shops you follow". One a day per shop.

-- following: false is a customer who unfollowed (an old customer stays off the list too)
create table if not exists public.shop_follows (
  shop_id uuid not null references public.shops(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  following boolean not null default true,
  created_at timestamptz not null default now(),
  primary key (shop_id, user_id)
);
create index if not exists shop_follows_user on public.shop_follows (user_id);
alter table public.shop_follows enable row level security;
revoke all on public.shop_follows from anon, authenticated;

create table if not exists public.shop_news (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  kind text not null check (kind in ('new', 'sale', 'black_friday', 'restock')),
  body text not null default '' check (char_length(body) <= 200),
  product_ids uuid[] not null default '{}' check (cardinality(product_ids) between 1 and 6),
  coupon_id bigint references public.coupons(id) on delete set null,
  ends_on date,
  sent int not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists shop_news_shop on public.shop_news (shop_id, id desc);
alter table public.shop_news enable row level security;
revoke all on public.shop_news from anon, authenticated;

-- Who hears a shop's news: its followers and its past customers, minus anyone who unfollowed, never the owner.
create or replace function public.shop_audience(p_shop uuid) returns setof uuid
language sql stable security definer set search_path = public as $$
  (select f.user_id from public.shop_follows f where f.shop_id = p_shop and f.following
   union
   select o.customer_id from public.orders o where o.shop_id = p_shop and o.customer_id is not null
     and not exists (select 1 from public.shop_follows f where f.shop_id = p_shop and f.user_id = o.customer_id and not f.following))
  except select s.owner_id from public.shops s where s.id = p_shop;
$$;

-- The one line customers read: "Black Friday: 15% off with code BF15." / "New: Coconut oil and 2 more."
create or replace function public.news_line(a public.shop_news) returns text
language plpgsql stable security definer set search_path = public as $$
declare c public.coupons; v_first text; n int := coalesce(cardinality(a.product_ids), 0); t text;
begin
  select name into v_first from public.products where id = a.product_ids[1];
  select * into c from public.coupons where id = a.coupon_id;
  t := case a.kind when 'new' then 'New: ' || coalesce(v_first, 'new products')
    when 'restock' then 'Back in stock: ' || coalesce(v_first, 'your favourites')
    when 'black_friday' then 'Black Friday' else 'Sale' end;
  if a.kind in ('new', 'restock') and n > 1 then t := t || ' and ' || (n - 1) || ' more'; end if;
  if c.id is not null then
    t := t || case when a.kind in ('new', 'restock') then '. ' else ': ' end
      || case when c.kind = 'percent' then c.value || '% off' else '₦' || to_char(c.value, 'FM999,999,999') || ' off' end
      || ' with code ' || c.code;
  elsif a.kind in ('sale', 'black_friday') and v_first is not null then
    t := t || ' on ' || v_first || case when n > 1 then ' and more' else '' end;
  end if;
  return t || '.';
end $$;

create or replace function public.news_live(a public.shop_news) returns boolean
language sql stable set search_path = public as $$
  select a.created_at > now() - interval '14 days' and (a.ends_on is null or a.ends_on >= (now() at time zone 'Africa/Lagos')::date);
$$;

create or replace function public.news_json(a public.shop_news) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', a.id, 'kind', a.kind, 'line', public.news_line(a), 'body', a.body, 'ends_on', a.ends_on,
    'at', a.created_at, 'live', public.news_live(a),
    'code', (select c.code from public.coupons c where c.id = a.coupon_id),
    'off', (select jsonb_build_object('kind', c.kind, 'value', c.value) from public.coupons c where c.id = a.coupon_id),
    'products', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'price', p.price, 'sale_price', p.sale_price,
        'photo_path', p.photo_path) order by array_position(a.product_ids, p.id))
      from public.products p where p.id = any(a.product_ids) and p.active and not p.hidden_by_admin), '[]'::jsonb));
$$;

-- The shop page: following it or not, how many follow, and its latest live news.
create or replace function public.shop_follow(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'following', auth.uid() is not null and exists (select 1 from public.shop_audience(s.id) u where u = auth.uid()),
    'followers', (select count(*) from public.shop_audience(s.id)),
    'mine', auth.uid() is not null and s.owner_id = auth.uid(),
    'news', (select public.news_json(a) from public.shop_news a where a.shop_id = s.id and public.news_live(a) order by a.id desc limit 1))
  from public.shops s where s.slug = lower(p_slug) and public.shop_open(s);
$$;

create or replace function public.follow_shop(p_slug text, p_on boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.shops;
begin
  if auth.uid() is null then raise exception 'Sign in to follow shops.'; end if;
  select * into s from public.shops where slug = lower(p_slug);
  if not found or not public.shop_open(s) then raise exception 'This shop isn''t open right now.'; end if;
  if s.owner_id = auth.uid() then raise exception 'This is your own shop.'; end if;
  insert into public.shop_follows (shop_id, user_id, following) values (s.id, auth.uid(), coalesce(p_on, true))
    on conflict (shop_id, user_id) do update set following = excluded.following;
  return public.shop_follow(p_slug);
end $$;

-- The Shops tab: live news from the shops this customer hears from, newest first.
create or replace function public.my_feed() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by id desc), '[]'::jsonb) from (
    select a.id, public.news_json(a) || jsonb_build_object('shop', jsonb_build_object('name', s.name, 'slug', s.slug)) x
    from public.shop_news a join public.shops s on s.id = a.shop_id
    where auth.uid() is not null and public.news_live(a) and public.shop_open(s)
      and exists (select 1 from public.shop_audience(s.id) u where u = auth.uid())
    order by a.id desc limit 20) q;
$$;

-- The Shop tab: who will hear, whether today's announcement is used, and the last ten.
create or replace function public.my_news() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'audience', (select count(*) from public.shop_audience(s.id)),
    'posted_today', exists (select 1 from public.shop_news a where a.shop_id = s.id
      and (a.created_at at time zone 'Africa/Lagos')::date = (now() at time zone 'Africa/Lagos')::date),
    'list', coalesce((select jsonb_agg(public.news_json(a) || jsonb_build_object('sent', a.sent) order by a.id desc)
      from (select * from public.shop_news where shop_id = s.id order by id desc limit 10) a), '[]'::jsonb))
  from public.shops s where s.owner_id = auth.uid();
$$;

create or replace function public.post_news(p_kind text, p_body text, p_products uuid[], p_coupon bigint, p_ends date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s public.shops; a public.shop_news; v_ids uuid[]; v_today date := (now() at time zone 'Africa/Lagos')::date;
  v_text text; v_sent int := 0; u uuid;
begin
  select * into s from public.shops where owner_id = auth.uid();
  if not found then raise exception 'Not allowed.'; end if;
  if s.status <> 'active' then raise exception 'Your shop isn''t open right now.'; end if;
  if p_kind not in ('new', 'sale', 'black_friday', 'restock') then raise exception 'Pick what you''re announcing.'; end if;
  if exists (select 1 from public.shop_news where shop_id = s.id and (created_at at time zone 'Africa/Lagos')::date = v_today) then
    raise exception 'You''ve announced today already. Announce again tomorrow.'; end if;
  select array_agg(id order by array_position(p_products, id)) into v_ids from public.products
    where shop_id = s.id and id = any(coalesce(p_products, '{}')) and active and not hidden_by_admin;
  if v_ids is null then raise exception 'Pick at least one product.'; end if;
  if cardinality(v_ids) > 6 then raise exception 'Pick up to 6 products.'; end if;
  if p_coupon is not null and not exists (select 1 from public.coupons where id = p_coupon and shop_id = s.id and active
      and (ends_on is null or ends_on >= v_today) and (max_uses is null or (select count(*) from public.orders o where o.coupon_id = p_coupon) < max_uses)) then
    raise exception 'That discount code isn''t on. Pick another or none.'; end if;
  if p_ends is not null and p_ends < v_today then raise exception 'Pick an end date from today on.'; end if;
  if exists (select 1 from regexp_matches(regexp_replace(coalesce(p_body, ''), '[\s.-]', '', 'g'), '\d+', 'g') x where char_length(x[1]) >= 10) then
    raise exception 'Leave account and phone numbers out of announcements.'; end if;
  insert into public.shop_news (shop_id, kind, body, product_ids, coupon_id, ends_on)
    values (s.id, p_kind, left(trim(coalesce(p_body, '')), 200), v_ids, p_coupon, p_ends) returning * into a;
  v_text := public.news_line(a) || case when a.body <> '' then ' ' || a.body else '' end;
  for u in select * from public.shop_audience(s.id) loop
    perform public.notify(u, null, 'shop_news', s.name, v_text, '/' || s.slug);
    v_sent := v_sent + 1;
  end loop;
  update public.shop_news set sent = v_sent where id = a.id;
  return public.news_json(a) || jsonb_build_object('sent', v_sent);
end $$;

-- Shops near you also says which shops are on sale now and which are new this week.
create or replace function public.shops_near() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('name', s.name, 'slug', s.slug, 'sells', s.sells, 'location', s.location,
      'photo_path', (select p.photo_path from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin
        order by p.created_at desc limit 1),
      -- On sale now: the newest discount code that's on ("15% OFF"), or SALE for sale news or a sale banner
      'deal', coalesce((select case when c.kind = 'percent' then c.value || '% OFF' else '₦' || to_char(c.value, 'FM999,999,999') || ' OFF' end
          from public.coupons c where c.shop_id = s.id and c.active and (c.ends_on is null or c.ends_on >= (now() at time zone 'Africa/Lagos')::date)
            and (c.max_uses is null or (select count(*) from public.orders o where o.coupon_id = c.id) < c.max_uses)
          order by c.created_at desc limit 1),
        case when exists (select 1 from public.shop_news n where n.shop_id = s.id and n.kind in ('sale', 'black_friday') and public.news_live(n))
          or (s.banner <> '' and (s.banner_until is null or s.banner_until >= (now() at time zone 'Africa/Lagos')::date)) then 'SALE' end),
      -- New this week: opened, or added products, in the last 7 days
      'fresh', s.reviewed_at > now() - interval '7 days' or exists (select 1 from public.products p where p.shop_id = s.id and p.active
        and not p.hidden_by_admin and p.created_at > now() - interval '7 days'))
      || public.shop_rating(s.id) order by s.created_at), '[]'::jsonb)
  from public.shops s
  where public.shop_open(s) and not public.shop_owes(s.id) and not s.pay_test
    and exists (select 1 from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin);
$$;

revoke all on function public.shop_audience(uuid), public.news_line(public.shop_news), public.news_json(public.shop_news),
  public.shop_follow(text), public.follow_shop(text, boolean), public.my_feed(), public.my_news(),
  public.post_news(text, text, uuid[], bigint, date) from public, anon, authenticated;
grant execute on function public.shop_follow(text) to anon, authenticated;
grant execute on function public.follow_shop(text, boolean), public.my_feed(), public.my_news(),
  public.post_news(text, text, uuid[], bigint, date) to authenticated;

-- ---------- alerts: saved carts and cart reminders, weekly summaries, slower sales ----------
create table if not exists public.saved_carts (
  user_id uuid not null references auth.users(id) on delete cascade,
  shop_id uuid not null references public.shops(id) on delete cascade,
  items jsonb not null,               -- { "product id" or "product id:size id": quantity }, as on the phone
  count int not null default 0,
  updated_at timestamptz not null default now(),
  reminders smallint not null default 0 check (reminders between 0 and 2),
  primary key (user_id, shop_id)
);
alter table public.saved_carts enable row level security;
revoke all on public.saved_carts from anon, authenticated;

-- The phone sends the cart a moment after it changes (an empty cart is forgotten). Signed out: nothing is kept.
create or replace function public.save_cart(p_slug text, p_items jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_shop uuid; v_items jsonb; v_count int;
begin
  if auth.uid() is null then return; end if;
  select id into v_shop from public.shops where slug = lower(p_slug);
  if v_shop is null then return; end if;
  select coalesce(jsonb_object_agg(k, least(q, 99)), '{}'::jsonb), coalesce(sum(least(q, 99)), 0) into v_items, v_count
  from (select key as k, (value #>> '{}')::numeric::int as q from jsonb_each(case when jsonb_typeof(p_items) = 'object' then p_items else '{}' end)
        where key ~ '^[0-9a-f-]{36}(:[0-9a-zA-Z_-]{1,40})?$' and (value #>> '{}') ~ '^[0-9]{1,3}$' limit 50) x
  where q > 0;
  if v_count = 0 then
    delete from public.saved_carts where user_id = auth.uid() and shop_id = v_shop;
    return;
  end if;
  insert into public.saved_carts (user_id, shop_id, items, count) values (auth.uid(), v_shop, v_items, v_count)
  on conflict (user_id, shop_id) do update set items = excluded.items, count = excluded.count,
    updated_at = case when saved_carts.items is distinct from excluded.items then now() else saved_carts.updated_at end,
    reminders = case when saved_carts.items is distinct from excluded.items then 0 else saved_carts.reminders end;
end $$;

-- (not once they've ordered from the shop since: that cart became the order)
create or replace function public.my_cart(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce((select c.items from public.saved_carts c join public.shops s on s.id = c.shop_id
    where c.user_id = auth.uid() and s.slug = lower(p_slug)
      and not exists (select 1 from public.orders o where o.shop_id = c.shop_id and o.customer_id = c.user_id and o.created_at > c.updated_at)),
    '{}'::jsonb);
$$;

-- Reminds customers about carts they left, from 9am to 8pm Lagos time: 3 hours after the last change, and once more a
-- day after. Not if they've ordered from that shop since, the shop isn't open, or nothing in it is for sale any more.
-- Carts older than 3 days are left alone. p_hour stands in for the Lagos hour, for tests.
create or replace function public.remind_carts(p_hour int default null) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; h int := coalesce(p_hour, extract(hour from now() at time zone 'Africa/Lagos')::int);
  v_first text; v_left int;
begin
  if h not between 9 and 20 then return 0; end if;
  perform set_config('shopdesk.system', 'on', true);
  for r in
    select c.user_id, c.shop_id, c.items, c.count, c.reminders, s.name, s.slug from public.saved_carts c join public.shops s on s.id = c.shop_id
    where public.shop_open(s) and c.updated_at > now() - interval '3 days'
      and ((c.reminders = 0 and c.updated_at < now() - interval '3 hours') or (c.reminders = 1 and c.updated_at < now() - interval '24 hours'))
      and not exists (select 1 from public.orders o where o.shop_id = c.shop_id and o.customer_id = c.user_id and o.created_at > c.updated_at)
  loop
    -- the dearest thing still for sale leads the reminder
    select (array_agg(p.name order by coalesce(p.sale_price, p.price) desc, p.name))[1], count(*) into v_first, v_left
    from public.products p
    where p.id in (select split_part(k, ':', 1)::uuid from jsonb_object_keys(r.items) k) and p.active and not p.hidden_by_admin;
    if v_left = 0 then
      update public.saved_carts set reminders = 2 where user_id = r.user_id and shop_id = r.shop_id;
      continue;
    end if;
    perform public.notify(r.user_id, null, 'cart_reminder',
      case when r.count = 1 then 'You left 1 item' else 'You left ' || r.count || ' items' end,
      v_first || case when v_left > 1 then ' and ' || (v_left - 1) || ' more are' else ' is' end || ' waiting at ' || r.name || '.',
      '/' || r.slug || '/cart');
    update public.saved_carts set reminders = reminders + 1 where user_id = r.user_id and shop_id = r.shop_id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- What a shop sold between two moments: money in for paid orders (without delivery), how many, and the best seller.
create or replace function public.shop_sold(p_shop uuid, p_from timestamptz, p_to timestamptz) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'total', coalesce(sum(o.items_total), 0), 'orders', count(*),
    'best', (select i.name from public.order_items i join public.orders x on x.id = i.order_id
      where x.shop_id = p_shop and x.status in ('paid', 'out', 'delivered') and x.paid_at >= p_from and x.paid_at < p_to
      group by i.name order by sum(i.qty) desc, i.name limit 1))
  from public.orders o
  where o.shop_id = p_shop and o.status in ('paid', 'out', 'delivered') and o.paid_at >= p_from and o.paid_at < p_to;
$$;

-- This week so far against the same days and hours last week (weeks start Monday, Lagos time).
create or replace function public.week_pace(p_shop uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  with w as (select (date_trunc('week', now() at time zone 'Africa/Lagos') at time zone 'Africa/Lagos') as monday)
  select jsonb_build_object(
    'so_far', (public.shop_sold(p_shop, w.monday, now())->>'total')::int,
    'last', (public.shop_sold(p_shop, w.monday - interval '7 days', now() - interval '7 days')->>'total')::int)
  from w;
$$;

-- The Sales tab: is this week slower? slow when last week had ₦10,000 or more by now and this week has under 60% of it,
-- from Wednesday on. sale_on: a quick sale is already running.
create or replace function public.sales_pace() returns jsonb
language sql stable security definer set search_path = public as $$
  select p || jsonb_build_object('slow', extract(isodow from now() at time zone 'Africa/Lagos') >= 3
      and (p->>'last')::int >= 10000 and (p->>'so_far')::int < (p->>'last')::int * 0.6,
    'sale_on', exists (select 1 from public.coupons c where c.shop_id = s.id and c.code ~ '^SAVE(5|10|15|20)$' and c.active
      and c.ends_on >= (now() at time zone 'Africa/Lagos')::date))
  from public.shops s, lateral (select public.week_pace(s.id) as p) x
  where s.owner_id = auth.uid();
$$;

-- One tap from the slow-sales card: a discount code (SAVE10 and the like) on for 3 days, and the sale banner saying so.
-- Returns the code, ready to announce.
create or replace function public.quick_sale(p_percent int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.shops; v_code text; v_id bigint; v_end date := (now() at time zone 'Africa/Lagos')::date + 3;
begin
  select * into s from public.shops where owner_id = auth.uid();
  if not found then raise exception 'Not allowed.'; end if;
  if p_percent not in (5, 10, 15, 20) then raise exception 'Pick 5, 10, 15 or 20 percent.'; end if;
  v_code := 'SAVE' || p_percent;
  insert into public.coupons (shop_id, code, kind, value, ends_on, active) values (s.id, v_code, 'percent', p_percent, v_end, true)
  on conflict (shop_id, code) do update set kind = 'percent', value = excluded.value, ends_on = excluded.ends_on, active = true,
    min_total = 0, max_uses = null
  returning id into v_id;
  update public.shops set banner = p_percent || '% off everything with code ' || v_code || ' until ' || to_char(v_end, 'FMDay'),
    banner_until = v_end where id = s.id;
  return jsonb_build_object('id', v_id, 'code', v_code, 'ends_on', v_end);
end $$;

-- Monday summaries (8 to 11am Lagos time) and slow-week alerts (Wednesday to Saturday, 10am to 6pm), at most one of each
-- a week per shop. p_hour and p_dow (1 Monday … 7 Sunday) stand in for the Lagos time, for tests.
create or replace function public.shop_summaries(p_hour int default null, p_dow int default null) returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; h int := coalesce(p_hour, extract(hour from now() at time zone 'Africa/Lagos')::int);
  d int := coalesce(p_dow, extract(isodow from now() at time zone 'Africa/Lagos')::int);
  v_mon timestamptz := date_trunc('week', now() at time zone 'Africa/Lagos') at time zone 'Africa/Lagos';
  v_last jsonb; v_prev jsonb; v_pace jsonb; v_change text;
begin
  perform set_config('shopdesk.system', 'on', true);
  if d = 1 and h between 8 and 11 then
    for r in select s.id, s.owner_id from public.shops s where s.status = 'active'
      and not exists (select 1 from public.shop_nudges sn where sn.shop_id = s.id and sn.kind = 'weekly' and sn.sent_at > now() - interval '6 days')
    loop
      v_last := public.shop_sold(r.id, v_mon - interval '7 days', v_mon);
      v_prev := public.shop_sold(r.id, v_mon - interval '14 days', v_mon - interval '7 days');
      continue when (v_last->>'orders')::int = 0;
      v_change := case when (v_prev->>'total')::int > 0 then
          case when (v_last->>'total')::int >= (v_prev->>'total')::int then ', up ' else ', down ' end
          || round(abs((v_last->>'total')::numeric - (v_prev->>'total')::int) * 100 / (v_prev->>'total')::int) || '%'
        else '' end;
      perform public.notify(r.owner_id, null, 'weekly', 'Your week: ' || public.naira((v_last->>'total')::int),
        (v_last->>'orders') || case when (v_last->>'orders')::int = 1 then ' order' else ' orders' end || v_change || '.'
          || coalesce(' Best seller: ' || (v_last->>'best') || '.', ''),
        '/#sales');
      insert into public.shop_nudges (shop_id, kind) values (r.id, 'weekly');
      n := n + 1;
    end loop;
  end if;
  if d between 3 and 6 and h between 10 and 17 then
    for r in select s.id, s.owner_id from public.shops s where s.status = 'active'
      and not exists (select 1 from public.shop_nudges sn where sn.shop_id = s.id and sn.kind = 'slow' and sn.sent_at > now() - interval '6 days')
    loop
      v_pace := public.week_pace(r.id);
      continue when (v_pace->>'last')::int < 10000 or (v_pace->>'so_far')::int >= (v_pace->>'last')::int * 0.6;
      perform public.notify(r.owner_id, null, 'slow_sales', 'Sales are slower this week',
        public.naira((v_pace->>'so_far')::int) || ' so far, ' || public.naira((v_pace->>'last')::int)
          || ' by now last week.', '/#sales');
      insert into public.shop_nudges (shop_id, kind) values (r.id, 'slow');
      n := n + 1;
    end loop;
  end if;
  return n;
end $$;

revoke all on function public.save_cart(text, jsonb), public.my_cart(text), public.remind_carts(int), public.shop_sold(uuid, timestamptz, timestamptz),
  public.week_pace(uuid), public.sales_pace(), public.quick_sale(int), public.shop_summaries(int, int) from public, anon, authenticated;
grant execute on function public.save_cart(text, jsonb), public.my_cart(text), public.sales_pace(), public.quick_sale(int) to authenticated;

-- ---------- ShopDesk Delivery: the courier service that has the booking ----------
alter table public.shipments add column if not exists provider text not null default 'shipbubble';
alter table public.shipments drop constraint if exists shipments_provider_check;
alter table public.shipments add constraint shipments_provider_check check (provider in ('shipbubble'));
-- orders whose courier was Fez book Shipbubble's cheapest courier at the price the customer paid (updates/044.sql)
update public.orders set delivery_quote = (delivery_quote - 'token' - 'service_code') || '{"courier_id": null, "name": "ShopDesk Delivery"}'::jsonb
where delivery_quote->>'courier_id' = 'fez';

create or replace function public.money_quote_info(p_order bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); s public.shops; st public.settings;
begin
  select * into st from public.settings where id = 1;
  if not public.delivery_on_for(v.shop_id) then raise exception 'ShopDesk Delivery isn''t on yet.'; end if;
  if v.mode <> 'delivery' then raise exception 'This order is a pick-up.'; end if;
  if v.status <> 'awaiting' or v.amount_paid > 0 then raise exception 'The fee is locked once paid.'; end if;
  if char_length(trim(v.address)) < 5 then raise exception 'This order has no delivery address.'; end if;
  select * into s from public.shops where id = v.shop_id;
  if char_length(trim(s.pickup_address)) < 5 then raise exception 'Add your pickup address on the Shop tab first.'; end if;
  if s.bank = 'Other bank' or s.account_number !~ '^[0-9]{10}$' then
    raise exception 'ShopDesk Delivery is paid online, so pick your bank by name under Your shop.'; end if;
  return public.money_quote_info_paid(v.id);
end $$;

create or replace function public.money_quote_info_paid(p_order bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'order', jsonb_build_object('id', o.id, 'name', o.customer_name, 'phone', o.customer_phone, 'address', o.address, 'area', o.area,
      'lat', o.delivery_lat, 'lng', o.delivery_lng, 'email', (select email from auth.users where id = o.customer_id)),
    'shop', jsonb_build_object('id', s.id, 'name', s.name, 'phone', s.whatsapp, 'pickup_address', s.pickup_address, 'pickup_code', s.pickup_code,
      'sells', s.sells, 'email', (select email from auth.users where id = s.owner_id)),
    'items', (select jsonb_agg(jsonb_build_object('name', i.name, 'price', i.price, 'qty', i.qty) order by i.id) from public.order_items i where i.order_id = o.id),
    'margin', (select delivery_margin from public.settings where id = 1))
  from public.orders o join public.shops s on s.id = o.shop_id where o.id = p_order;
$$;

-- The courier is booked: save it (with which courier has it), and the order goes out with the courier.
create or replace function public.money_save_shipment(p_order bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); v_eta timestamptz; v_cost int := greatest(coalesce((p->>'cost')::int, 0), 0);
begin
  if v.status <> 'paid' then raise exception 'Only paid orders can be booked.'; end if;
  v_eta := least(greatest(coalesce((p->>'eta')::timestamptz, now() + interval '2 days'), now() + interval '1 hour'), now() + interval '14 days');
  insert into public.shipments (order_id, shop_id, sb_order, provider, courier, status, tracking_url, tracking_code, cost, price)
  values (v.id, v.shop_id, p->>'sb_order', 'shipbubble',
    left(coalesce(p->>'courier', ''), 80), left(coalesce(p->>'status', 'pending'), 40),
    left(p->>'tracking_url', 300), left(p->>'tracking_code', 80), v_cost,
    coalesce((v.delivery_quote->>'price')::int, v.delivery_fee, 0));
  update public.orders set status = 'out', out_at = now(), rider_name = left(coalesce(p->>'courier', 'Courier'), 60),
    rider_phone = left(coalesce(p->>'courier_phone', ''), 20), deliver_by = v_eta, confirmed_at = coalesce(confirmed_at, now()),
    courier_spent = courier_spent + v_cost
  where id = v.id;
end $$;

revoke all on function public.money_quote_info_paid(bigint) from public, anon, authenticated;

-- ---------- shop verification: ID photo and selfie, checked by you ----------
-- a new bank account means the tick has to be earned again
create or replace function public.shops_verify_reset() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.verify_status in ('verified', 'pending') and (new.account_number is distinct from old.account_number
      or new.account_name is distinct from old.account_name or new.bank is distinct from old.bank) then
    new.verify_status := 'none'; new.verified_at := null; new.verify_note := '';
  end if;
  return new;
end $$;
drop trigger if exists shops_verify_reset on public.shops;
create trigger shops_verify_reset before update of account_number, account_name, bank on public.shops
  for each row execute function public.shops_verify_reset();

-- who may add or see a verification photo: the shop (its own folder, add only) and you
create or replace function public.verify_photo_access(p_name text, p_upload boolean default false) returns boolean
language sql stable security definer set search_path = public as $$
  select case when p_upload then (storage.foldername(p_name))[1] = public.my_shop_id()::text
    and exists (select 1 from public.shops s where s.id = public.my_shop_id() and s.verify_status in ('none', 'rejected'))
  else public.is_admin() end;
$$;
revoke execute on function public.verify_photo_access(text, boolean) from public, anon;
grant execute on function public.verify_photo_access(text, boolean) to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('verify-photos', 'verify-photos', false, 5242880, array['image/jpeg'])
  on conflict (id) do nothing;
drop policy if exists verify_photos_insert on storage.objects;
create policy verify_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'verify-photos' and public.verify_photo_access(name, true));
drop policy if exists verify_photos_read on storage.objects;
create policy verify_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'verify-photos' and public.verify_photo_access(name, false));
drop policy if exists verify_photos_admin_delete on storage.objects;
create policy verify_photos_admin_delete on storage.objects for delete to authenticated
  using (bucket_id = 'verify-photos' and public.is_admin());

-- the shop sends its two photos
-- The same names, spelt the same, none missing or extra (the order can differ: IDs and banks list them differently).
create or replace function public.name_key(t text) returns text
language sql immutable set search_path = public as $$
  select coalesce(string_agg(w, ' ' order by w), '') from regexp_split_to_table(upper(regexp_replace(coalesce(t, ''), '[^A-Za-z]+', ' ', 'g')), ' ') w where w <> '';
$$;
create or replace function public.same_names(a text, b text) returns boolean
language sql immutable set search_path = public as $$
  select public.name_key(a) <> '' and public.name_key(a) = public.name_key(b);
$$;
drop function if exists public.submit_verification(text, text);
create or replace function public.submit_verification(p_id_photo text, p_selfie text, p_id_name text) returns void
language plpgsql security definer set search_path = public as $$
declare v public.shops; v_dir text;
begin
  select * into v from public.shops where id = public.my_shop_id() for update;
  if not found then raise exception 'Set up your shop first.'; end if;
  if v.verify_status = 'verified' then raise exception 'Your shop is already verified.'; end if;
  if v.verify_status = 'pending' then raise exception 'We are already checking your shop.'; end if;
  if char_length(trim(coalesce(v.account_name, ''))) = 0 then raise exception 'Add your bank account first.'; end if;
  if char_length(trim(coalesce(p_id_name, ''))) < 3 then raise exception 'Type your full name as it is on your ID.'; end if;
  -- strict: the names on the ID are the bank account's names
  if not public.same_names(p_id_name, v.account_name) then
    raise exception 'The name on your ID must be your bank account name, %. Use a bank account in the name on your ID.', v.account_name; end if;
  v_dir := v.id::text || '/';
  -- a photo of the ID is all that's asked for (p_selfie is no longer sent; kept so older apps still work)
  if coalesce(p_id_photo, '') not like v_dir || '%' or (p_selfie is not null and (p_selfie not like v_dir || '%' or p_id_photo = p_selfie)) then
    raise exception 'Add a photo of your ID.';
  end if;
  update public.shops set verify_status = 'pending', verify_note = '', verify_sent_at = now(), id_photo = p_id_photo, selfie_photo = p_selfie, id_name = left(trim(p_id_name), 120)
  where id = v.id;
  -- a new shop: this is when it goes to ShopDesk for approval
  if v.status = 'pending' then perform public.notify_admins('new_shop', 'New shop waiting', v.name, '/admin#applications');
  else perform public.notify_admins('verify', 'Shop to verify', v.name, '/admin#applications'); end if;
end $$;
revoke all on function public.submit_verification(text, text, text) from public, anon;
grant execute on function public.submit_verification(text, text, text) to authenticated;

-- new shops waiting for approval and where their ID check is: none (not sent), pending, verified or rejected
create or replace function public.admin_application_checks() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_object_agg(id, verify_status) from public.shops where status = 'pending'), '{}'::jsonb);
end $$;
revoke all on function public.admin_application_checks() from public, anon;
grant execute on function public.admin_application_checks() to authenticated;

-- your list of shops waiting to be verified
create or replace function public.admin_verifications() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'status', s.status, 'owner_email', u.email,
      'bank', s.bank, 'account_name', s.account_name, 'sent_at', s.verify_sent_at, 'id_photo', s.id_photo, 'selfie_photo', s.selfie_photo, 'id_name', s.id_name) order by s.verify_sent_at)
    from public.shops s left join auth.users u on u.id = s.owner_id where s.verify_status = 'pending'), '[]'::jsonb);
end $$;

-- you decide; the photos' paths come back so the app deletes them, and the shop hears it in its ShopDesk chat
create or replace function public.admin_verify_shop(p_shop uuid, p_ok boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.shops; v_note text := left(trim(coalesce(p_note, '')), 300);
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into v from public.shops where id = p_shop for update;
  if not found then raise exception 'Shop not found.'; end if;
  if v.verify_status <> 'pending' then raise exception 'This shop is not waiting to be verified.'; end if;
  if not p_ok and char_length(v_note) < 5 then raise exception 'Write why (the shop sees it).'; end if;
  update public.shops set verify_status = case when p_ok then 'verified' else 'rejected' end, verify_note = case when p_ok then '' else v_note end,
    verified_at = case when p_ok then now() end, id_photo = null, selfie_photo = null
  where id = v.id;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), case when p_ok then 'verify' else 'verify_reject' end, v.id, coalesce(nullif(v_note, ''), 'verified'));
  perform public.shopdesk_says(v.id, case when p_ok
    then v.name || ' is verified. Customers now see the tick on your shop page.'
    else 'We couldn''t verify ' || v.name || ': ' || v_note || E'\nTry again in the Shop tab.' end);
  return jsonb_build_object('photos', (select coalesce(jsonb_agg(x), '[]'::jsonb) from unnest(array[v.id_photo, v.selfie_photo]) x where x is not null));
end $$;
revoke all on function public.admin_verifications(), public.admin_verify_shop(uuid, boolean, text) from public, anon;
grant execute on function public.admin_verifications(), public.admin_verify_shop(uuid, boolean, text) to authenticated;

-- ---------- payments that go wrong: refunds, orders brought back, and what shops owe back ----------
alter table public.online_payments add column if not exists split boolean not null default false; -- the shop's share went straight to the shop
alter table public.online_payments add column if not exists debt_part integer not null default 0 check (debt_part >= 0); -- kept from the shop's share for what it owes
alter table public.online_payments add column if not exists gateway_id text; -- the gateway's own id for the payment (for refunds)
alter table public.online_payments add column if not exists refund_amount integer check (refund_amount > 0);
alter table public.online_payments add column if not exists refund_status text check (refund_status in ('due', 'done', 'failed'));
alter table public.online_payments add column if not exists refund_note text;

-- What a shop owes ShopDesk: its share of a payment that was refunded to the customer
create table if not exists public.shop_debts (
  id bigint generated always as identity primary key,
  shop_id uuid not null references public.shops(id) on delete cascade,
  amount integer not null check (amount > 0),
  recovered integer not null default 0 check (recovered >= 0),
  reason text not null default '' check (char_length(reason) <= 200),
  reference text,
  created_at timestamptz not null default now(),
  cleared_at timestamptz,
  forgiven_by uuid references auth.users(id) on delete set null
);
create index if not exists shop_debts_open on public.shop_debts (shop_id) where cleared_at is null;
alter table public.shop_debts enable row level security;
revoke all on public.shop_debts from anon, authenticated;

create or replace function public.shop_debt_left(p_shop uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce(sum(amount - recovered), 0)::int from public.shop_debts where shop_id = p_shop and cleared_at is null;
$$;

-- An order cancelled for not being paid takes its items back off the shelf, if they are all still there.
create or replace function public.unstock(p_order bigint) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform 1 from public.products where id in (select product_id from public.order_items where order_id = p_order) order by id for update;
  if exists (select 1 from public.order_items i left join public.products p on p.id = i.product_id
             where i.order_id = p_order and (p.id is null or not p.active or p.hidden_by_admin)) then return false; end if;
  if exists (select 1 from (select option_id, sum(qty)::int q from public.order_items where order_id = p_order and option_id is not null group by option_id) i
             left join public.product_options o on o.id = i.option_id where o.id is null or o.stock < i.q) then return false; end if;
  if exists (select 1 from (select product_id, sum(qty)::int q from public.order_items where order_id = p_order and option_id is null group by product_id) i
             join public.products p on p.id = i.product_id where p.stock < i.q or exists (select 1 from public.product_options o where o.product_id = p.id)) then return false; end if;
  update public.product_options po set stock = po.stock - i.q
  from (select option_id, sum(qty)::int q from public.order_items where order_id = p_order and option_id is not null group by option_id) i where po.id = i.option_id;
  update public.products p set stock = p.stock - i.q
  from (select product_id, sum(qty)::int q from public.order_items where order_id = p_order and option_id is null group by product_id) i where p.id = i.product_id;
  return true;
end $$;
revoke all on function public.unstock(bigint), public.shop_debt_left(uuid) from public, anon, authenticated;

-- Payments already started for an order that haven't come in yet (checked before a new one opens)
create or replace function public.money_open_refs(p_order bigint) returns text[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(reference order by created_at desc), '{}') from public.online_payments
  where order_id = p_order and status = 'started' and created_at > now() - interval '3 days';
$$;
revoke all on function public.money_open_refs(bigint) from public, anon, authenticated;

-- The money function says how the refund went
create or replace function public.money_refund_result(p_ref text, p_ok boolean, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare p public.online_payments; v public.orders; v_code text;
begin
  select * into p from public.online_payments where reference = p_ref for update;
  if not found or p.refund_status is distinct from 'due' then return; end if;
  select * into v from public.orders where id = p.order_id;
  v_code := public.order_code((select order_prefix from public.shops where id = v.shop_id), v.id);
  update public.online_payments set refund_status = case when p_ok then 'done' else 'failed' end, refund_note = left(coalesce(p_note, ''), 200)
  where reference = p.reference;
  insert into public.audit_log (actor, action, shop_id, detail) values (null, case when p_ok then 'refund_done' else 'refund_failed' end, p.shop_id,
    left(v_code || ': ' || public.naira(p.refund_amount) || case when p_ok then ' refunded through ' else ' could NOT be refunded through ' end
      || initcap(p.provider) || ' (ref ' || p.reference || ')' || coalesce('. ' || nullif(p_note, ''), ''), 300));
  perform set_config('shopdesk.system', 'on', true);
  if p_ok then
    perform public.notify(v.customer_id, v.id, 'refund', 'Refund on its way', public.naira(p.refund_amount) || ' for ' || v_code
      || ' is going back to you. Banks take 1 to 7 working days to show it.', '/o/' || v.public_token);
  else
    perform public.notify_admins('money', 'Refund failed: do it by hand', v_code || ' · ' || public.naira(p.refund_amount) || ' · ' || initcap(p.provider), '/admin#log');
  end if;
end $$;
revoke all on function public.money_refund_result(text, boolean, text) from public, anon, authenticated;

-- Your list of what shops owe, and forgiving a debt
create or replace function public.admin_shop_debts() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'shop', s.name, 'slug', s.slug, 'shop_id', s.id, 'amount', d.amount, 'left', d.amount - d.recovered,
      'reason', d.reason, 'at', d.created_at, 'reminded', s.debt_reminded_at) order by d.created_at)
    from public.shop_debts d join public.shops s on s.id = d.shop_id where d.cleared_at is null), '[]'::jsonb);
end $$;
create or replace function public.admin_forgive_debt(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare d public.shop_debts;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  update public.shop_debts set cleared_at = now(), forgiven_by = auth.uid() where id = p_id and cleared_at is null returning * into d;
  if not found then raise exception 'Already cleared.'; end if;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'debt_forgiven', d.shop_id,
    'Forgave ' || public.naira(d.amount - d.recovered) || ': ' || d.reason);
end $$;
revoke all on function public.admin_shop_debts(), public.admin_forgive_debt(bigint) from public, anon;
grant execute on function public.admin_shop_debts(), public.admin_forgive_debt(bigint) to authenticated;

-- ---------- what a shop owes, when it stops selling online (see updates/047.sql) ----------
-- Debts come off the next online sales with no time limit. A shop that owes and has had no online sale take anything off
-- for 14 days is reminded (and the admin told), then every 7 days until it's cleared. It can pay it off online from its
-- dashboard (ShopDesk keeps the whole payment), and the admin can record a transfer it sent.
alter table public.shops add column if not exists debt_reminded_at timestamptz;

create table if not exists public.debt_payments (
  reference text primary key check (char_length(reference) between 8 and 60),
  shop_id uuid not null references public.shops(id) on delete cascade,
  amount integer not null check (amount > 0),
  provider text,
  gateway_id text,
  status text not null default 'started' check (status in ('started', 'paid')),
  created_at timestamptz not null default now(),
  paid_at timestamptz
);
create index if not exists debt_payments_shop on public.debt_payments (shop_id);
alter table public.debt_payments enable row level security;
revoke all on public.debt_payments from anon, authenticated;

-- money a shop pays back clears its debts oldest first; returns how much of it went on debts
create or replace function public.debt_apply(p_shop uuid, p_amount int) returns int
language plpgsql security definer set search_path = public as $$
declare d record; v_left int := greatest(p_amount, 0); v_take int;
begin
  for d in select * from public.shop_debts where shop_id = p_shop and cleared_at is null order by id for update loop
    exit when v_left <= 0;
    v_take := least(v_left, d.amount - d.recovered);
    update public.shop_debts set recovered = recovered + v_take, cleared_at = case when recovered + v_take >= amount then now() end where id = d.id;
    v_left := v_left - v_take;
  end loop;
  return greatest(p_amount, 0) - v_left;
end $$;

-- when a shop's debt last moved: its newest open debt, the last sale something was kept from, or the last time it paid
create or replace function public.shop_debt_moved(p_shop uuid) returns timestamptz
language sql stable security definer set search_path = public as $$
  select greatest(
    (select max(created_at) from public.shop_debts where shop_id = p_shop and cleared_at is null),
    (select max(paid_at) from public.online_payments where shop_id = p_shop and status = 'paid' and debt_part > 0),
    (select max(paid_at) from public.debt_payments where shop_id = p_shop and status = 'paid'));
$$;

-- the signed-in shop starts paying off everything it owes, online
create or replace function public.money_start_debt_payment(p_ref text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.shops; v_left int;
begin
  select * into s from public.shops where owner_id = auth.uid();
  if not found then raise exception 'Shop not found.'; end if;
  v_left := public.shop_debt_left(s.id);
  if v_left <= 0 then raise exception 'You owe nothing.'; end if;
  insert into public.debt_payments (reference, shop_id, amount) values (p_ref, s.id, v_left);
  return jsonb_build_object('amount', v_left, 'email', (select email from auth.users where id = auth.uid()),
    'shop', jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug));
end $$;

-- the gateway says the shop paid: it comes off what it owes, oldest first. Safe to run more than once.
create or replace function public.money_debt_paid(p_ref text, p_kobo bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.debt_payments; s public.shops; v_got int; v_used int; v_left int;
begin
  select * into p from public.debt_payments where reference = p_ref for update;
  if not found then raise exception 'Unknown payment.'; end if;
  if p.status = 'paid' then return jsonb_build_object('already', true, 'left', public.shop_debt_left(p.shop_id)); end if;
  perform set_config('shopdesk.system', 'on', true);
  v_got := (coalesce(p_kobo, 0) / 100)::int;
  update public.debt_payments set status = 'paid', paid_at = now() where reference = p_ref;
  select * into s from public.shops where id = p.shop_id;
  v_used := public.debt_apply(s.id, v_got);
  v_left := public.shop_debt_left(s.id);
  if v_left = 0 then update public.shops set debt_reminded_at = null where id = s.id; end if;
  insert into public.audit_log (actor, action, shop_id, detail) values (null, 'debt_paid', s.id,
    left(s.name || ' paid ' || public.naira(v_got) || ' online for what it owed (ref ' || p_ref || '). ' || public.naira(v_left) || ' still owed.', 300));
  if v_got > v_used then
    insert into public.audit_log (actor, action, shop_id, detail) values (null, 'debt_overpaid', s.id,
      left(s.name || ' paid ' || public.naira(v_got - v_used) || ' more than it owed (ref ' || p_ref || '). Send it back to the shop.', 300));
    perform public.notify_admins('debt_overpaid', 'Paid too much · ' || s.name, s.name || ' paid ' || public.naira(v_got - v_used)
      || ' more than it owed. Send it back to the shop.', '/admin#money');
  end if;
  perform public.notify(s.owner_id, null, 'debt_paid', 'Payment received', public.naira(v_got) || ' received. '
    || case when v_left > 0 then public.naira(v_left) || ' is still owed.' else 'You owe nothing now, and your customers can pay you directly again.' end, '/');
  return jsonb_build_object('paid', v_got, 'left', v_left);
end $$;

-- Admin: a shop sent what it owes by transfer
create or replace function public.admin_debt_paid(p_shop uuid, p_amount int) returns int
language plpgsql security definer set search_path = public as $$
declare s public.shops; v_used int; v_left int;
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Type the amount you received.'; end if;
  select * into s from public.shops where id = p_shop;
  if not found then raise exception 'Shop not found.'; end if;
  if public.shop_debt_left(s.id) <= 0 then raise exception 'This shop owes nothing.'; end if;
  if p_amount > public.shop_debt_left(s.id) then raise exception 'That is more than the shop owes (%).', public.naira(public.shop_debt_left(s.id)); end if;
  v_used := public.debt_apply(s.id, p_amount);
  v_left := public.shop_debt_left(s.id);
  if v_left = 0 then update public.shops set debt_reminded_at = null where id = s.id; end if;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'debt_transfer', s.id,
    left('Received ' || public.naira(v_used) || ' by transfer from ' || s.name || '. ' || public.naira(v_left) || ' still owed.', 300));
  perform public.notify(s.owner_id, null, 'debt_paid', 'Payment received', public.naira(v_used) || ' received by transfer. '
    || case when v_left > 0 then public.naira(v_left) || ' is still owed.' else 'You owe nothing now, and your customers can pay you directly again.' end, '/');
  return v_left;
end $$;

revoke all on function public.debt_apply(uuid, int), public.shop_debt_moved(uuid), public.money_start_debt_payment(text), public.money_debt_paid(text, bigint),
  public.admin_debt_paid(uuid, int) from public, anon, authenticated;
grant execute on function public.admin_debt_paid(uuid, int) to authenticated;

-- ---------- refunds that go back by themselves, and couriers that are watched (see updates/042.sql) ----------

alter table public.orders add column if not exists back_at timestamptz;        -- the courier gave it back: the 7 days start again
alter table public.orders add column if not exists late_warned_at timestamptz; -- the shop was told to send it
alter table public.shipments add column if not exists stall_warned_at timestamptz;

-- Money going back to a customer. The money function sends each one through the gateway that took the payment.
create table if not exists public.refunds (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.orders(id) on delete cascade,
  shop_id uuid not null references public.shops(id) on delete cascade,
  payment_ref text not null references public.online_payments(reference),
  amount integer not null check (amount > 0),
  shop_part integer not null default 0 check (shop_part >= 0), -- what had reached the shop: it owes this back
  reason text not null default '' check (char_length(reason) <= 200),
  status text not null default 'due' check (status in ('due', 'sending', 'done', 'failed')),
  note text,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
create index if not exists refunds_due on public.refunds (id) where status = 'due';
create index if not exists refunds_order on public.refunds (order_id);
alter table public.refunds enable row level security;
revoke all on public.refunds from anon, authenticated;
-- What couriers have been paid for an order (a booking cancelled before pickup comes back off it)
alter table public.orders add column if not exists courier_spent integer not null default 0 check (courier_spent >= 0);

-- What can still go back from one online payment: what it paid towards the order (not the card fee or ShopDesk's fee),
-- less what has gone back or is going back already.
create or replace function public.refund_room(p public.online_payments) returns int
language sql stable security definer set search_path = public as $$
  select case when p.status <> 'paid' then 0 else greatest(p.amount - coalesce(p.refund_amount, 0)
    - coalesce((select sum(r.amount) from public.refunds r where r.payment_ref = p.reference), 0), 0)::int end;
$$;
create or replace function public.order_refund_room(p_order bigint) returns int
language sql stable security definer set search_path = public as $$
  select coalesce(sum(public.refund_room(p)), 0)::int from public.online_payments p where p.order_id = p_order and p.status = 'paid';
$$;

-- Puts money going back to the customer of an order paid online (p_amount null: everything that can go back). ShopDesk
-- sends it straight away. ShopDesk covers only delivery money it still has; the rest is added to what the shop owes and
-- comes off its next online sales (the items' money went to the shop, and delivery spent on a courier can't come back).
-- Returns the amount.
create or replace function public.refund_online(p_order bigint, p_amount int, p_reason text) returns int
language plpgsql security definer set search_path = public as $$
declare v public.orders; p public.online_payments; v_left int := coalesce(p_amount, 2147483647); v_take int; v_room int;
  v_shop int; v_free int; v_items int; v_done int; v_deliv int; v_total int := 0; v_owed int := 0; v_code text;
begin
  select * into v from public.orders where id = p_order for update;
  if not found or v_left < 1 then return 0; end if;
  v_code := public.order_code((select order_prefix from public.shops where id = v.shop_id), v.id);
  -- A refund comes off the items' money first, then delivery. ShopDesk covers the delivery part only out of the delivery
  -- money it still has (paid for delivery, less what couriers were paid and what ShopDesk already sent back).
  select coalesce(sum(amount - coalesce(refund_amount, 0)), 0) - coalesce(sum(delivery_part), 0), coalesce(sum(delivery_part), 0)
    into v_items, v_deliv from public.online_payments where order_id = v.id and status = 'paid';
  v_done := coalesce((select sum(amount) from public.refunds where order_id = v.id), 0);
  v_free := greatest(v_deliv - v.courier_spent - coalesce((select sum(r.amount - r.shop_part) from public.refunds r where r.order_id = v.id), 0), 0);
  for p in select * from public.online_payments where order_id = v.id and status = 'paid' order by paid_at desc, created_at desc for update loop
    exit when v_left <= 0;
    v_room := public.refund_room(p);
    continue when v_room <= 0;
    v_take := least(v_left, v_room);
    -- what ShopDesk covers: the delivery part of this refund, out of the delivery money it still has. The shop owes back
    -- the rest. A payment that wasn't split and paid off no debt never reached the shop: ShopDesk still has it.
    v_shop := least(greatest(v_done + v_take - greatest(v_done, v_items), 0), v_free);
    v_free := v_free - v_shop;
    v_shop := case when p.split or coalesce(p.debt_part, 0) > 0 then v_take - v_shop else 0 end;
    v_done := v_done + v_take;
    insert into public.refunds (order_id, shop_id, payment_ref, amount, shop_part, reason)
    values (v.id, v.shop_id, p.reference, v_take, v_shop, left(coalesce(p_reason, ''), 200));
    if v_shop > 0 then
      insert into public.shop_debts (shop_id, amount, reason, reference)
      values (v.shop_id, v_shop, left('Refund on ' || v_code || ': ' || coalesce(p_reason, ''), 200), p.reference);
    end if;
    v_left := v_left - v_take; v_total := v_total + v_take; v_owed := v_owed + v_shop;
  end loop;
  if v_total > 0 then
    insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'refund_started', v.shop_id,
      left(v_code || ': ' || public.naira(v_total) || ' going back to the customer (' || coalesce(p_reason, '') || ')'
        || case when v_owed > 0 then '. The shop owes back ' || public.naira(v_owed) else '' end, 300));
  end if;
  if v_owed > 0 then
    perform public.shopdesk_says(v.shop_id, public.naira(v_total) || ' for ' || v_code || ' is going back to the customer. ShopDesk sends it, and '
      || public.naira(v_owed) || ' of it comes off your next online sales. Until then your customers pay online only.');
  end if;
  return v_total;
end $$;

-- The money function says how a refund went.
create or replace function public.money_refund_sent(p_id bigint, p_ok boolean, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare r public.refunds; v public.orders; v_code text; v_by text;
begin
  update public.refunds set status = case when p_ok then 'done' else 'failed' end, note = left(coalesce(p_note, ''), 200), sent_at = now()
  where id = p_id and status = 'sending' returning * into r;
  if not found then return; end if;
  select * into v from public.orders where id = r.order_id;
  v_code := public.order_code((select order_prefix from public.shops where id = v.shop_id), v.id);
  v_by := initcap((select provider from public.online_payments where reference = r.payment_ref));
  insert into public.audit_log (actor, action, shop_id, detail) values (null, case when p_ok then 'refund_done' else 'refund_failed' end, r.shop_id,
    left(v_code || ': ' || public.naira(r.amount) || case when p_ok then ' refunded through ' else ' could NOT be refunded through ' end
      || v_by || ' (ref ' || r.payment_ref || ')' || coalesce('. ' || nullif(p_note, ''), ''), 300));
  perform set_config('shopdesk.system', 'on', true);
  if p_ok then
    perform public.notify(v.customer_id, v.id, 'refund', 'Refund on its way', public.naira(r.amount) || ' for ' || v_code
      || ' is going back to your card or account. Banks take 1 to 7 working days to show it.', '/o/' || v.public_token);
  else
    perform public.notify_admins('money', 'Refund failed: check it', v_code || ' · ' || public.naira(r.amount) || ' · ' || v_by || coalesce(' · ' || nullif(p_note, ''), ''), '/admin#money');
  end if;
end $$;

-- What a shop owes ShopDesk (shown on its Orders tab)
create or replace function public.my_shop_debt() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('left', public.shop_debt_left(s.id),
    'items', coalesce((select jsonb_agg(jsonb_build_object('amount', d.amount - d.recovered, 'reason', d.reason, 'at', d.created_at) order by d.id)
      from public.shop_debts d where d.shop_id = s.id and d.cleared_at is null), '[]'::jsonb))
  from public.shops s where s.owner_id = auth.uid();
$$;






-- Every 10 minutes (cron below): paid delivery orders that haven't gone out (warned at 5 days, cancelled and refunded at
-- 7), and couriers that haven't picked up a day after booking.
create or replace function public.money_tidy() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; v_back int;
begin
  perform set_config('shopdesk.system', 'on', true);
  n := n + public.returns_tidy();
  for r in
    select o.id, o.late_warned_at, s.owner_id, public.order_code(s.order_prefix, o.id) as code, greatest(o.paid_at, coalesce(o.back_at, o.paid_at)) as since,
      o.courier_spent as spent
    from public.orders o join public.shops s on s.id = o.shop_id
    where o.status = 'paid' and o.mode = 'delivery' and o.paid_at is not null
      and greatest(o.paid_at, coalesce(o.back_at, o.paid_at)) < now() - interval '5 days'
      and not exists (select 1 from public.shipments sh where sh.order_id = o.id)
      and public.order_refund_room(o.id) > 0
      and not exists (select 1 from public.payments pm where pm.order_id = o.id and pm.method <> 'online')
  loop
    if r.since < now() - interval '7 days' then
      perform public.restock(array[r.id]);
      update public.orders set status = 'cancelled', done_at = now(), cancel_reason = 'not_sent' where id = r.id;
      -- delivery money already spent on a courier that brought it back doesn't go back
      v_back := public.refund_online(r.id, greatest(public.order_refund_room(r.id) - r.spent, 0), 'not sent in 7 days');
      perform public.notify(r.owner_id, r.id, 'cancelled', r.code || ' cancelled', 'Not sent within 7 days. ' || public.naira(v_back)
        || ' went back to the customer and comes off your next online sales.', '/?order=' || r.id || '#orders');
      insert into public.audit_log (actor, action, shop_id, detail)
      select null, 'auto_cancel', o.shop_id, left(r.code || ': paid but not sent in 7 days. Cancelled and ' || public.naira(v_back) || ' refunded.', 300)
      from public.orders o where o.id = r.id;
      n := n + 1;
    elsif r.late_warned_at is null or r.late_warned_at < r.since then
      perform public.notify(r.owner_id, r.id, 'late', 'Send ' || r.code || ' now', 'It''s paid. Send it by ' || public.lagos_time(r.since + interval '7 days')
        || ', or it''s cancelled and the customer refunded.', '/?order=' || r.id || '#orders');
      update public.orders set late_warned_at = now() where id = r.id;
      n := n + 1;
    end if;
  end loop;
  for r in
    select sh.order_id, sh.courier, s.owner_id, s.name, public.order_code(s.order_prefix, sh.order_id) as code
    from public.shipments sh join public.orders o on o.id = sh.order_id join public.shops s on s.id = sh.shop_id
    where o.status = 'out' and sh.status in ('pending', 'confirmed', 'rider_assigned') and sh.created_at < now() - interval '24 hours' and sh.stall_warned_at is null
  loop
    perform public.notify(r.owner_id, r.order_id, 'courier_late', r.courier || ' hasn''t picked up ' || r.code,
      'Booked a day ago and still not collected. ShopDesk is chasing the courier.', '/?order=' || r.order_id || '#orders');
    perform public.notify_admins('courier_late', 'Courier late · ' || r.code, r.name || ' · ' || r.courier || ' hasn''t picked up in 24 hours. Chase it with Shipbubble support.', '/admin#money');
    update public.shipments set stall_warned_at = now() where order_id = r.order_id;
    n := n + 1;
  end loop;
  -- a shop that owes and has had nothing taken off its sales for 14 days: reminded (and the admin told), then every 7 days
  for r in
    select s.id, s.owner_id, s.name, public.shop_debt_left(s.id) as owed
    from public.shops s
    where exists (select 1 from public.shop_debts d where d.shop_id = s.id and d.cleared_at is null)
      and (s.debt_reminded_at is null or s.debt_reminded_at < now() - interval '7 days')
      and public.shop_debt_moved(s.id) < now() - interval '14 days'
  loop
    continue when r.owed <= 0;
    perform public.notify(r.owner_id, null, 'debt_due', 'You owe ShopDesk ' || public.naira(r.owed),
      'No online sale has paid it off in 14 days. Pay it now from your dashboard, or it keeps coming off your next online sales.', '/');
    perform public.notify_admins('debt_due', 'Owed ' || public.naira(r.owed) || ' · ' || r.name,
      r.name || ' owes ' || public.naira(r.owed) || ' and nothing has come off its sales for 14 days. They have been asked to pay.', '/admin#money');
    update public.shops set debt_reminded_at = now() where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- A shop that owes ShopDesk for a refund: its customers pay online only until it's cleared (so it comes off the sale).
create or replace function public.money_switches(p_shop text default null) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('online', st.online_pay_on, 'fee_by', st.paystack_fee_by,
    'delivery', st.delivery_on or exists (select 1 from public.shops s where s.pay_test
      and (case when p_shop is null then s.owner_id = auth.uid() else s.slug = p_shop end)),
    'owes', p_shop is not null and exists (select 1 from public.shops s where s.slug = p_shop and public.shop_debt_left(s.id) > 0))
  from public.settings st where st.id = 1;
$$;

-- Admin: the latest refunds, for Payments & delivery
create or replace function public.admin_refunds() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(x order by x.created_at desc) from (
    select r.id, r.created_at, r.amount, r.shop_part, r.reason, r.status, r.note, s.name as shop, public.order_code(s.order_prefix, r.order_id) as code
    from public.refunds r join public.shops s on s.id = r.shop_id order by r.created_at desc limit 100) x), '[]'::jsonb);
end $$;
create or replace function public.admin_retry_refund(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  update public.refunds set status = 'due', note = null where id = p_id and status = 'failed';
  if not found then raise exception 'Only a failed refund can be tried again.'; end if;
  insert into public.audit_log (actor, action, shop_id, detail) select auth.uid(), 'refund_retry', shop_id, 'Trying refund ' || id || ' again (' || public.naira(amount) || ')' from public.refunds where id = p_id;
end $$;


-- The customer's pay box: a shop that owes ShopDesk is paid online only; refunds on the order
create or replace function public.order_money(p_token uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'online', (st.online_pay_on or s.pay_test) and s.status = 'active' and s.bank <> 'Other bank' and s.account_number ~ '^[0-9]{10}$'
      and o.status in ('awaiting', 'part') and not (o.mode = 'delivery' and o.delivery_paid_by = 'customer' and o.delivery_fee is null),
    'fee', case when st.paystack_fee_by = 'customer' then public.online_fee(st.online_service_fee +
      o.items_total + case when o.delivery_paid_by = 'customer' then coalesce(o.delivery_fee, 0) else 0 end - o.amount_paid) else 0 end,
    'service', st.online_service_fee,
    -- the gateways the customer can pick from
    'gateways', case when s.pay_test then array['paystack', 'monnify', 'flutterwave'] else st.pay_gateways end,
    -- a ShopDesk Delivery order is paid online only; wait: the shop hasn't picked the courier yet
    'online_only', o.delivery_by = 'shopdesk' or public.shop_debt_left(s.id) > 0,
    'wait', (st.delivery_on or s.pay_test) and o.mode = 'delivery' and o.delivery_by <> 'shopdesk' and o.confirmed_at is null and o.status = 'awaiting',
    'delivery_by', o.delivery_by,
    'courier', o.delivery_quote->>'name',
    'shipment', (select jsonb_build_object('courier', sh.courier, 'status', sh.status, 'tracking_url', sh.tracking_url, 'tracking_code', sh.tracking_code,
        'steps', sh.steps, 'rider', sh.rider) from public.shipments sh where sh.order_id = o.id),
    -- money going back to the customer
    'refunds', coalesce((select jsonb_agg(jsonb_build_object('amount', r.amount, 'status', r.status, 'at', coalesce(r.sent_at, r.created_at)) order by r.id)
      from public.refunds r where r.order_id = o.id), '[]'::jsonb))
  from public.orders o join public.shops s on s.id = o.shop_id cross join public.settings st where o.public_token = p_token and st.id = 1;
$$;


revoke all on function public.refund_room(public.online_payments), public.order_refund_room(bigint), public.refund_online(bigint, int, text),
  public.money_refund_sent(bigint, boolean, text), public.money_tidy(),
  public.money_switches(text), public.my_shop_debt(), public.admin_refunds(), public.admin_retry_refund(bigint), public.cancel_text(text) from public, anon, authenticated;
grant execute on function public.money_switches(text) to anon, authenticated;
grant execute on function public.my_shop_debt(), public.admin_refunds(), public.admin_retry_refund(bigint),
  public.answer_problem(bigint, text, text, int, text[]), public.admin_decide_problem(bigint, text, text, int) to authenticated;

-- Every 10 minutes: late orders and couriers, then refunds are sent and alerts go out. Needs pg_cron and pg_net.
do $money$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'shopdesk-money';
    perform cron.schedule('shopdesk-money', '*/10 * * * *',
      $job$select public.money_tidy(); select net.http_post(url := 'https://buvzjgzoctmpgthelddr.supabase.co/functions/v1/money', body := '{"action":"refunds"}'::jsonb); select net.http_post(url := 'https://buvzjgzoctmpgthelddr.supabase.co/functions/v1/push', body := '{"action":"flush"}'::jsonb)$job$);
  end if;
end $money$;

-- ---------- flags, returns and the shop rules ----------
-- A flag for the shop: ShopDesk decided a complaint against it, or it didn't collect a return in time. The shop hears it in
-- its ShopDesk chat. 3 flags in 90 days close its page (status suspended) until you review it; you're told.
create or replace function public.add_shop_flag(p_shop uuid, p_problem bigint, p_reason text) returns int
language plpgsql security definer set search_path = public as $$
declare s public.shops; n int;
begin
  select * into s from public.shops where id = p_shop for update;
  if not found then return 0; end if;
  if p_problem is not null and exists (select 1 from public.shop_flags where problem_id = p_problem) then return 0; end if;
  insert into public.shop_flags (shop_id, problem_id, reason) values (s.id, p_problem, left(p_reason, 200));
  select count(*) into n from public.shop_flags where shop_id = s.id and created_at > now() - interval '90 days';
  insert into public.audit_log (actor, action, shop_id, detail) values (null, 'flag', s.id, left('Flag ' || n || ' in 90 days: ' || p_reason, 300));
  if n >= 3 and s.status = 'active' then
    update public.shops set status = 'suspended' where id = s.id;
    insert into public.audit_log (actor, action, shop_id, detail) values (null, 'set_status:suspended', s.id, '3 flags in 90 days (automatic)');
    perform public.shopdesk_says(s.id, 'Flag ' || n || ': ' || p_reason || E'.\nYou have 3 flags in 90 days, so your shop page is closed for now. Reply here and ShopDesk will review it.');
    perform public.notify_admins('admin_flag', 'Shop closed · 3 flags', s.name || ' · ' || p_reason, '/admin#shops');
  elsif n = 2 then
    perform public.shopdesk_says(s.id, 'Flag 2 of 3 (final warning): ' || p_reason || E'.\nOne more flag in 90 days and your shop page closes. Sell only items in good condition, exactly as shown.');
  elsif n = 1 then
    perform public.shopdesk_says(s.id, 'Flag 1 of 3: ' || p_reason || E'.\nSell only items in good condition, exactly as shown. 3 flags in 90 days close your shop page.');
  end if;
  return n;
end $$;
revoke all on function public.add_shop_flag(uuid, bigint, text) from public, anon, authenticated;

-- The shop: its flags in the last 90 days, and whether it has accepted the current shop rules.
create or replace function public.my_shop_flags() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('rules_ok', s.rules_v >= 2, 'flags', coalesce((select jsonb_agg(jsonb_build_object('reason', f.reason, 'at', f.created_at) order by f.created_at desc)
    from public.shop_flags f where f.shop_id = s.id and f.created_at > now() - interval '90 days'), '[]'::jsonb))
  from public.shops s where s.id = public.my_shop_id();
$$;
grant execute on function public.my_shop_flags() to authenticated;

-- The shop accepts the current shop rules (shops that opened before them must, before adding products).
create or replace function public.accept_shop_rules() returns void
language plpgsql security definer set search_path = public as $$
begin
  if public.my_shop_id() is null then raise exception 'Set up your shop first.'; end if;
  update public.shops set rules_v = 2 where id = public.my_shop_id() and rules_v < 2;
end $$;
grant execute on function public.accept_shop_rules() to authenticated;

-- No new products until the shop has accepted the current rules.
create or replace function public.products_rules_check() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('shopdesk.system', true), '') <> 'on' and (select rules_v from public.shops where id = new.shop_id) < 2 then
    raise exception 'Accept the updated shop rules first.';
  end if;
  return new;
end $$;
drop trigger if exists products_rules on public.products;
create trigger products_rules before insert on public.products for each row execute function public.products_rules_check();

-- The refund once an item comes back (or wasn't collected in time): paid online, ShopDesk sends it now and it comes off the
-- shop's next online sales; paid to the shop's account, the shop has 48 hours to send it, like a refund you order.
create or replace function public.return_refund(p_problem bigint, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare pr public.problems; v public.orders; v_room int; v_sent int;
begin
  select * into pr from public.problems where id = p_problem for update;
  select * into v from public.orders where id = pr.order_id;
  v_room := public.order_refund_room(v.id);
  if v_room > 0 then
    v_sent := public.refund_online(v.id, least(pr.refund_amount, v_room), p_reason);
    update public.problems set status = 'sorted', closed_at = now(), owed_amount = greatest(v_sent, 1), owed_sent_at = now(), owed_paid_at = now(),
      owed_cleared_by = 'shopdesk', refund_auto = true where id = pr.id;
  else
    update public.problems set status = 'sorted', closed_at = now(), owed_amount = pr.refund_amount, owed_by = now() + interval '48 hours' where id = pr.id;
  end if;
end $$;
revoke all on function public.return_refund(bigint, text) from public, anon, authenticated;

-- The shop got the item back: the customer is refunded.
create or replace function public.return_got(p_order bigint) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); pr public.problems; s public.shops; online boolean;
begin
  select * into pr from public.problems where order_id = v.id for update;
  if not found or pr.reply is distinct from 'return' or pr.status <> 'answered' or pr.return_got_at is not null then raise exception 'There''s no return waiting on this order.'; end if;
  online := public.order_refund_room(v.id) > 0;
  update public.problems set return_got_at = now() where id = pr.id;
  perform public.return_refund(pr.id, 'the item came back');
  select * into s from public.shops where id = v.shop_id;
  perform public.notify(v.customer_id, v.id, 'problem_answer', s.name, public.order_code(s.order_prefix, v.id) || ': the shop got it back. '
    || case when online then public.naira(pr.refund_amount) || ' is going back to your card or account.' else 'It refunds ' || public.naira(pr.refund_amount) || ' within 48 hours.' end,
    '/o/' || v.public_token);
end $$;
grant execute on function public.return_got(bigint) to authenticated;

-- The customer won't give it back: ShopDesk decides.
create or replace function public.return_stuck(p_order bigint) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); pr public.problems; s public.shops; c text;
begin
  select * into pr from public.problems where order_id = v.id for update;
  if not found or pr.reply is distinct from 'return' or pr.status <> 'answered' or pr.return_got_at is not null then raise exception 'There''s no return waiting on this order.'; end if;
  update public.problems set status = 'with_shopdesk', escalated_at = now(), escalated_by = 'shop' where id = pr.id;
  select * into s from public.shops where id = v.shop_id;
  c := public.order_code(s.order_prefix, v.id);
  perform public.notify(v.customer_id, v.id, 'problem_escalated', 'ShopDesk is deciding · ' || c, 'The shop says it couldn''t get the item back.', '/o/' || v.public_token);
  perform public.notify_admins('admin_problem', 'Return stuck · ' || c, s.name || ' · ' || public.kind_text(pr.kind), '/admin#problems');
end $$;
grant execute on function public.return_stuck(bigint) to authenticated;

-- Returns not collected within 3 days: the customer is refunded anyway and the shop gets a flag. Run by money_tidy().
create or replace function public.returns_tidy() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in
    select p.id, p.order_id, p.kind, p.refund_amount, o.customer_id, o.public_token, s.id as shop_id, s.owner_id, s.name, public.order_code(s.order_prefix, o.id) as code
    from public.problems p join public.orders o on o.id = p.order_id join public.shops s on s.id = p.shop_id
    where p.reply = 'return' and p.status = 'answered' and p.return_got_at is null and p.answered_at < now() - interval '3 days'
  loop
    perform public.return_refund(r.id, 'return not collected in 3 days');
    perform public.notify(r.customer_id, r.order_id, 'problem_answer', r.name, r.code || ': the shop didn''t collect it in 3 days, so you''re refunded '
      || public.naira(r.refund_amount) || '. Keep the item.', '/o/' || r.public_token);
    perform public.notify(r.owner_id, r.order_id, 'decided', 'Return not collected · ' || r.code, 'The customer is refunded and keeps the item.', '/?order=' || r.order_id || '#orders');
    perform public.add_shop_flag(r.shop_id, r.id, 'Return not collected in 3 days · ' || r.code);
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.returns_tidy() from public, anon, authenticated;
