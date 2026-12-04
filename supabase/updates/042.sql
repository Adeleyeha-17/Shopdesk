-- 042: refunds go back by themselves, and couriers are watched.
--   Refunds: on an order paid online, the money goes back to the customer's card or account through the gateway that
--   took it, with nobody sending anything by hand: when the shop answers a problem with Refund, when ShopDesk decides
--   the customer was right, when the shop cancels a paid order, and when a paid delivery order isn't sent within 5 days
--   (the shop is warned at 3). ShopDesk sends it; the part that had already reached the shop comes off the shop's next
--   online sales, and until it is cleared the shop's customers can only pay online (Direct to shop is hidden). The card
--   fee and ShopDesk's fee are not refunded. Orders paid straight to the shop's account are refunded by the shop as before.
--   Couriers: the customer hears each step (rider assigned, picked up, out for delivery), a pickup that hasn't happened a
--   day after booking is flagged to the shop and to you, and the shop can change courier in one tap. A courier that
--   cancels or returns the parcel puts the order back with the shop to book again.
-- Run after 041. Safe to run more than once.

alter table public.orders add column if not exists back_at timestamptz;        -- the courier gave it back: the 5 days start again
alter table public.orders add column if not exists late_warned_at timestamptz; -- the shop was told to send it
alter table public.shipments add column if not exists stall_warned_at timestamptz;
alter table public.problems add column if not exists refund_auto boolean not null default false; -- ShopDesk sent the refund back itself

alter table public.orders drop constraint if exists orders_cancel_reason_check;
alter table public.orders add constraint orders_cancel_reason_check
  check (cancel_reason in ('unpaid', 'customer', 'out_of_stock', 'cant_deliver', 'customer_asked', 'other', 'not_sent'));
alter table public.problems drop constraint if exists problems_owed_cleared_by_check;
alter table public.problems add constraint problems_owed_cleared_by_check check (owed_cleared_by in ('customer', 'admin', 'auto', 'shopdesk'));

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

-- Puts money going back to the customer of an order paid online (p_amount null: everything that can go back). The part
-- that had reached the shop is added to what the shop owes and comes off its next online sales. Returns the amount.
create or replace function public.refund_online(p_order bigint, p_amount int, p_reason text) returns int
language plpgsql security definer set search_path = public as $$
declare v public.orders; p public.online_payments; v_left int := coalesce(p_amount, 2147483647); v_take int; v_room int;
  v_shop int; v_got int; v_total int := 0; v_owed int := 0; v_code text;
begin
  select * into v from public.orders where id = p_order;
  if not found or v_left < 1 then return 0; end if;
  v_code := public.order_code((select order_prefix from public.shops where id = v.shop_id), v.id);
  for p in select * from public.online_payments where order_id = v.id and status = 'paid' order by paid_at desc, created_at desc for update loop
    exit when v_left <= 0;
    v_room := public.refund_room(p);
    continue when v_room <= 0;
    v_take := least(v_left, v_room);
    -- the shop's share of this payment (what was kept for an earlier debt counts: it paid that debt off), less what it
    -- already owes back from it
    v_got := case when p.split then greatest(p.amount - p.delivery_part, 0) else 0 end
      - coalesce((select sum(d.amount) from public.shop_debts d where d.reference = p.reference), 0);
    v_shop := least(v_take, greatest(v_got, 0));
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

create or replace function public.cancel_text(p text) returns text
language sql immutable set search_path = public as $$
  select case p when 'unpaid' then 'not paid in 48 hours' when 'customer' then 'you cancelled it' when 'out_of_stock' then 'out of stock'
    when 'cant_deliver' then 'can''t deliver there' when 'customer_asked' then 'you asked to cancel'
    when 'not_sent' then 'the shop didn''t send it in time' else 'cancelled by the shop' end;
$$;

-- The shop cancels an order: an unpaid one, or one paid online that hasn't gone out (the money goes back by itself).
create or replace function public.cancel_order(p_order bigint, p_reason text default 'other', p_note text default '') returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if coalesce(p_reason, '') not in ('out_of_stock', 'cant_deliver', 'customer_asked', 'other') then raise exception 'Choose why you''re cancelling.'; end if;
  if v.status = 'paid' and public.order_refund_room(v.id) > 0 then
    if exists (select 1 from public.payments where order_id = v.id and method <> 'online') then
      raise exception 'Part of this order was paid to your account. Send that back from your bank app, then cancel.'; end if;
    perform public.restock(array[v.id]);
    update public.orders set status = 'cancelled', done_at = now(), cancel_reason = p_reason, cancel_note = left(trim(coalesce(p_note, '')), 200) where id = v.id;
    perform public.refund_online(v.id, null, 'cancelled by the shop');
    return;
  end if;
  if v.status <> 'awaiting' or v.amount_paid > 0 then
    raise exception 'Only unpaid orders, or orders paid online that haven''t gone out, can be cancelled.'; end if;
  -- the customer says the money is sent: check your bank app first; you can cancel a day after they said it
  if v.customer_says_paid and v.customer_says_paid_at > now() - interval '1 day' then
    raise exception 'The customer says they''ve paid. Check your bank app first.'; end if;
  perform public.restock(array[v.id]);
  update public.orders set status = 'cancelled', done_at = now(), cancel_reason = p_reason, cancel_note = left(trim(coalesce(p_note, '')), 200) where id = v.id;
end $$;

-- The shop answers a problem. A refund on an order paid online goes back to the customer by itself.
create or replace function public.answer_problem(p_order bigint, p_reply text, p_note text, p_refund int default null, p_photos text[] default '{}') returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); pr public.problems; late boolean; ph text; s public.shops; v_room int; v_auto boolean := false; v_cap int;
begin
  select * into pr from public.problems where order_id = v.id for update;
  if not found then raise exception 'There''s no problem on this order.'; end if;
  if pr.reply is not null or pr.status not in ('open', 'with_shopdesk') then raise exception 'You''ve already answered.'; end if;
  if p_reply is null or p_reply not in ('refund', 'resend', 'explain') then raise exception 'Choose how you''ll sort it.'; end if;
  if p_reply = 'explain' and char_length(trim(coalesce(p_note, ''))) < 10 then raise exception 'Say what happened.'; end if;
  if p_reply = 'refund' then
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
    refund_amount = case when p_reply = 'refund' then p_refund end, refund_auto = v_auto, answered_at = now(),
    status = case when late then 'with_shopdesk' else 'answered' end,
    escalated_at = case when late then coalesce(escalated_at, now()) else escalated_at end,
    escalated_by = case when late then coalesce(escalated_by, 'no_reply') else escalated_by end
  where id = pr.id;
  if v_auto then perform public.refund_online(v.id, p_refund, 'the shop refunded a problem'); end if;
  if p_reply = 'resend' then
    update public.order_items set packed = false where order_id = v.id;
    update public.orders set status = 'paid', out_at = null, deliver_by = null, done_at = null, received_at = null, received_by = null where id = v.id;
  end if;
  select * into s from public.shops where id = v.shop_id;
  perform public.notify(v.customer_id, v.id, 'problem_answer', s.name, public.order_code(s.order_prefix, v.id) || ': '
    || case when p_reply = 'refund' and v_auto then 'refund of ' || public.naira(p_refund) || ' is going back to your card or account.'
            when p_reply = 'refund' then 'refund of ' || public.naira(p_refund) || ' sent. Confirm when it arrives.'
            when p_reply = 'resend' then 'sending it again.' else 'the shop answered.' end, '/o/' || v.public_token);
end $$;

-- You decide a problem. A refund on an order paid online goes back to the customer straight away, and the shop pays it
-- back from its next online sales; otherwise the shop has 48 hours to send it.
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
end $$;

-- A status update from the courier (the money function checked it came from the courier). The customer hears each step;
-- a courier that cancels or sends the parcel back puts the order back with the shop to book again.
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
    update public.orders set status = 'paid', out_at = null, deliver_by = null, rider_name = '', rider_phone = '', back_at = now() where id = v.id;
    delete from public.shipments where order_id = v.id;
    perform public.notify(s.owner_id, v.id, 'delivery_cancelled', case when st = 'returned' then 'Courier sent it back' else 'Courier cancelled' end,
      sh.courier || case when st = 'returned' then ' couldn''t deliver ' else ' cancelled ' end || c
        || '. Book again or use your own rider within 5 days, or the customer is refunded.', '/?order=' || v.id || '#orders');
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

-- Everything the money function needs to change the courier of a booked order that hasn't been picked up yet.
create or replace function public.money_recourier_info(p_order bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); sh public.shipments;
begin
  select * into sh from public.shipments where order_id = v.id;
  if not found or v.status <> 'out' then raise exception 'This order isn''t booked with a courier.'; end if;
  if sh.status not in ('pending', 'confirmed', 'rider_assigned') then raise exception 'The courier already has it, so it can''t be changed now.'; end if;
  return jsonb_build_object('provider', sh.provider, 'sb_order', sh.sb_order, 'courier', sh.courier,
    'courier_id', coalesce(v.delivery_quote->>'courier_id', case when sh.provider = 'fez' then 'fez' end), 'info', public.money_quote_info_paid(v.id));
end $$;

-- The old courier is cancelled: the order goes back to the shop with the new courier picked (the customer's price stays).
create or replace function public.money_unbook(p_order bigint, p_quote jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order);
begin
  if v.status <> 'out' then raise exception 'This order isn''t booked with a courier.'; end if;
  delete from public.shipments where order_id = v.id;
  update public.orders set status = 'paid', out_at = null, deliver_by = null, rider_name = '', rider_phone = '', back_at = now(),
    delivery_quote = coalesce(p_quote, delivery_quote) || jsonb_build_object('price', coalesce((v.delivery_quote->>'price')::int, v.delivery_fee, 0))
  where id = v.id;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), 'courier_changed', v.shop_id,
    left(public.order_code((select order_prefix from public.shops where id = v.shop_id), v.id) || ': courier changed to ' || coalesce(p_quote->>'name', '?'), 300));
end $$;

-- Every 10 minutes (cron below): paid delivery orders that haven't gone out (warned at 3 days, cancelled and refunded at
-- 5), and couriers that haven't picked up a day after booking.
create or replace function public.money_tidy() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; v_back int;
begin
  perform set_config('shopdesk.system', 'on', true);
  for r in
    select o.id, o.late_warned_at, s.owner_id, public.order_code(s.order_prefix, o.id) as code, greatest(o.paid_at, coalesce(o.back_at, o.paid_at)) as since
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
      v_back := public.refund_online(r.id, null, 'not sent in 5 days');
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
      'Booked a day ago and still not collected. Open the order and tap Change courier.', '/?order=' || r.order_id || '#orders');
    perform public.notify_admins('courier_late', 'Courier late · ' || r.code, r.name || ' · ' || r.courier || ' hasn''t picked up in 24 hours', '/admin#money');
    update public.shipments set stall_warned_at = now() where order_id = r.order_id;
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

-- The customer's order page: whether ShopDesk sent a refund itself, and the money going back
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

-- A courier booking isn't "on its way" yet: the customer hears when it's picked up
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

revoke all on function public.refund_room(public.online_payments), public.order_refund_room(bigint), public.refund_online(bigint, int, text),
  public.money_refund_sent(bigint, boolean, text), public.money_recourier_info(bigint), public.money_unbook(bigint, jsonb), public.money_tidy(),
  public.money_switches(text), public.my_shop_debt(), public.admin_refunds(), public.admin_retry_refund(bigint), public.cancel_text(text) from public, anon, authenticated;
grant execute on function public.money_switches(text) to anon, authenticated;
grant execute on function public.my_shop_debt(), public.admin_refunds(), public.admin_retry_refund(bigint), public.cancel_order(bigint, text, text),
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
