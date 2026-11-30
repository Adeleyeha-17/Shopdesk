-- 040: a test shop can try ShopDesk Delivery while it is off for everyone else, like paying online (031).
--   Mark the shop with Make test shop in Admin. Its customers see ShopDesk Delivery at checkout, and the shop gets courier
--   prices and books them, with the live courier keys. Nobody else sees it, and no shop is told it has arrived.
-- Run after 039. Safe to run more than once.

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

create or replace function public.confirm_order(p_order bigint) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if v.status = 'cancelled' then raise exception 'This order was cancelled.'; end if;
  if v.mode = 'delivery' and v.delivery_paid_by = 'customer' and v.delivery_fee is null then raise exception 'Set the delivery fee first.'; end if;
  if v.mode = 'delivery' and v.delivery_by <> 'shopdesk' and v.confirmed_at is null and public.delivery_on_for(v.shop_id) then raise exception 'Pick a courier first.'; end if;
  update public.orders set confirmed_at = coalesce(confirmed_at, now()) where id = v.id;
end $$;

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

create or replace function public.money_book_info(p_order bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if not public.delivery_on_for(v.shop_id) then raise exception 'ShopDesk Delivery isn''t on yet.'; end if;
  if v.delivery_by <> 'shopdesk' or v.delivery_quote is null then raise exception 'This order isn''t set up for ShopDesk Delivery.'; end if;
  if v.status <> 'paid' then raise exception 'Only paid orders can be booked.'; end if;
  if not exists (select 1 from public.online_payments where order_id = v.id and status = 'paid') then raise exception 'This order wasn''t paid online.'; end if;
  if exists (select 1 from public.order_items where order_id = v.id and not packed) then raise exception 'Tick every item as packed first.'; end if;
  if exists (select 1 from public.shipments where order_id = v.id) then raise exception 'This order is already booked.'; end if;
  return jsonb_build_object('quote', v.delivery_quote, 'info', public.money_quote_info_paid(v.id));
end $$;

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

revoke all on function public.money_switches(text) from public, anon, authenticated;
grant execute on function public.money_switches(text) to anon, authenticated;
