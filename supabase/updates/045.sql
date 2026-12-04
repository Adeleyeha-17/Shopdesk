-- 045: ShopDesk never pays for delivery out of its own pocket.
--   * A courier is booked only if it costs no more than the delivery money the order still has.
--   * orders.courier_spent: what couriers have been paid for an order. A booking the courier brings back stays spent, so
--     it can't be booked again with ShopDesk Delivery (the shop sends it with its own rider), and that money isn't
--     refunded when an order that wasn't sent is cancelled.
--   * Refunds: ShopDesk covers only delivery money it still has; the rest comes off the shop's next online sales.
--   * Change courier is gone: Shipbubble can only cancel bookings made for a later day.
-- Run after 044. Safe to run more than once.
alter table public.orders add column if not exists courier_spent integer not null default 0 check (courier_spent >= 0);
update public.orders o set courier_spent = sh.cost from public.shipments sh where sh.order_id = o.id and o.courier_spent = 0 and sh.cost > 0;

drop function if exists public.money_recourier_info(bigint);
drop function if exists public.money_unbook(bigint, jsonb);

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
        || case when st = 'returned' then '. The delivery money went on that trip, so send it again with your own rider within 5 days, or the customer is refunded.'
           else '. Book again or use your own rider within 5 days, or the customer is refunded.' end, '/?order=' || v.id || '#orders');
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

create or replace function public.money_tidy() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; v_back int;
begin
  perform set_config('shopdesk.system', 'on', true);
  for r in
    select o.id, o.late_warned_at, s.owner_id, public.order_code(s.order_prefix, o.id) as code, greatest(o.paid_at, coalesce(o.back_at, o.paid_at)) as since,
      o.courier_spent as spent
    from public.orders o join public.shops s on s.id = o.shop_id
    where o.status = 'paid' and o.mode = 'delivery' and o.paid_at is not null
      and greatest(o.paid_at, coalesce(o.back_at, o.paid_at)) < now() - interval '3 days'
      and not exists (select 1 from public.shipments sh where sh.order_id = o.id)
      and public.order_refund_room(o.id) > 0
      and not exists (select 1 from public.payments pm where pm.order_id = o.id and pm.method <> 'online')
  loop
    if r.since < now() - interval '5 days' then
      perform public.restock(array[r.id]);
      update public.orders set status = 'cancelled', done_at = now(), cancel_reason = 'not_sent' where id = r.id;
      -- delivery money already spent on a courier that brought it back doesn't go back
      v_back := public.refund_online(r.id, greatest(public.order_refund_room(r.id) - r.spent, 0), 'not sent in 5 days');
      perform public.notify(r.owner_id, r.id, 'cancelled', r.code || ' cancelled', 'Not sent within 5 days. ' || public.naira(v_back)
        || ' went back to the customer and comes off your next online sales.', '/?order=' || r.id || '#orders');
      insert into public.audit_log (actor, action, shop_id, detail)
      select null, 'auto_cancel', o.shop_id, left(r.code || ': paid but not sent in 5 days. Cancelled and ' || public.naira(v_back) || ' refunded.', 300)
      from public.orders o where o.id = r.id;
      n := n + 1;
    elsif r.late_warned_at is null or r.late_warned_at < r.since then
      perform public.notify(r.owner_id, r.id, 'late', 'Send ' || r.code || ' now', 'It''s paid. Send it by ' || public.lagos_time(r.since + interval '5 days')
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
  return n;
end $$;

revoke all on function public.refund_online(bigint, int, text), public.money_tidy() from public, anon, authenticated;
