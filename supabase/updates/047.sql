-- 047: what a shop owes keeps coming off its next online sales with no time limit. A shop that owes and has had nothing
-- taken off its sales for 14 days is reminded (and the admin told), then every 7 days until it's cleared. It can pay it off
-- online from its dashboard, and the admin can record a transfer it sent. Run after 046.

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

create or replace function public.admin_shop_debts() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'shop', s.name, 'slug', s.slug, 'shop_id', s.id, 'amount', d.amount, 'left', d.amount - d.recovered,
      'reason', d.reason, 'at', d.created_at, 'reminded', s.debt_reminded_at) order by d.created_at)
    from public.shop_debts d join public.shops s on s.id = d.shop_id where d.cleared_at is null), '[]'::jsonb);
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
