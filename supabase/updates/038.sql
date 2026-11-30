-- 038: online payments that go wrong cost nobody anything for long.
--   * A second Pay on an order first checks the payment already started; if it went through, no new payment opens.
--   * Money for an order cancelled for not being paid in time brings the order back when its stock is still there.
--   * A short payment, a second payment, or one for an order that can't come back is refunded to the customer at once by
--     the money function (you get an alert only if the refund fails).
--   * When the shop's share of that payment had already gone to the shop, the shop owes it back: ShopDesk keeps it from
--     the shop's next online sales (the shop is told each time) until it is cleared. You can forgive a debt in Admin.
-- Run after 037. Safe to run more than once.

alter table public.online_payments drop constraint if exists online_payments_status_check;
alter table public.online_payments add constraint online_payments_status_check check (status in ('started', 'paid', 'short'));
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
  return coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'shop', s.name, 'slug', s.slug, 'amount', d.amount, 'left', d.amount - d.recovered,
      'reason', d.reason, 'at', d.created_at) order by d.created_at)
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

-- The payment for an order starts: what the shop owes ShopDesk (shop_debts) is kept from the shop's share this time.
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

-- The gateway confirmed a payment (the money function checked it with the gateway first). Safe to call twice.
-- Returns refund (naira) when money has to go back to the customer: the money function does it and reports back.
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
