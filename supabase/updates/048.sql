-- 048: flags and send-it-back returns. A complaint ShopDesk decides against a shop is a flag (1: warning, 2: final warning,
-- 3 in 90 days: the shop's page closes until ShopDesk reviews it). For a damaged or wrong item the shop can ask for it back
-- before refunding (the shop pays the pickup); not collected in 3 days, the customer is refunded and the shop is flagged.
-- Shops accept the updated shop rules before adding products. A customer with 3 complaints decided against them in 90 days
-- is blocked. Run after 047.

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
