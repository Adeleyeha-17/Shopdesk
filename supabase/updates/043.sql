-- 043: Fez is gone; ShopDesk Delivery books Shipbubble's couriers only.
--   A booking still with Fez can't be followed any more, so it is treated as cancelled by the courier: the order goes back
--   to the shop to book again (or use its own rider) within 5 days, or the customer is refunded. Its Fez tracking number
--   is kept in the Log.
-- Run after 042. Safe to run more than once.

insert into public.audit_log (actor, action, shop_id, detail)
select null, 'courier_removed', sh.shop_id, left(public.order_code(s.order_prefix, sh.order_id) || ': Fez booking ' || sh.sb_order
  || ' closed when Fez was removed. The order is back with the shop to book again.', 300)
from public.shipments sh join public.shops s on s.id = sh.shop_id where sh.provider = 'fez';
select public.money_ship_update(sb_order, '{"status":"cancelled"}'::jsonb) from public.shipments where provider = 'fez';
delete from public.shipments where provider = 'fez'; -- any left on an order that wasn't out

alter table public.shipments drop constraint if exists shipments_provider_check;
alter table public.shipments add constraint shipments_provider_check check (provider in ('shipbubble'));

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

create or replace function public.money_save_shipment(p_order bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); v_eta timestamptz;
begin
  if v.status <> 'paid' then raise exception 'Only paid orders can be booked.'; end if;
  v_eta := least(greatest(coalesce((p->>'eta')::timestamptz, now() + interval '2 days'), now() + interval '1 hour'), now() + interval '14 days');
  insert into public.shipments (order_id, shop_id, sb_order, provider, courier, status, tracking_url, tracking_code, cost, price)
  values (v.id, v.shop_id, p->>'sb_order', 'shipbubble',
    left(coalesce(p->>'courier', ''), 80), left(coalesce(p->>'status', 'pending'), 40),
    left(p->>'tracking_url', 300), left(p->>'tracking_code', 80), greatest(coalesce((p->>'cost')::int, 0), 0),
    coalesce((v.delivery_quote->>'price')::int, v.delivery_fee, 0));
  update public.orders set status = 'out', out_at = now(), rider_name = left(coalesce(p->>'courier', 'Courier'), 60),
    rider_phone = left(coalesce(p->>'courier_phone', ''), 20), deliver_by = v_eta, confirmed_at = coalesce(confirmed_at, now())
  where id = v.id;
end $$;

create or replace function public.money_recourier_info(p_order bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); sh public.shipments;
begin
  select * into sh from public.shipments where order_id = v.id;
  if not found or v.status <> 'out' then raise exception 'This order isn''t booked with a courier.'; end if;
  if sh.status not in ('pending', 'confirmed', 'rider_assigned') then raise exception 'The courier already has it, so it can''t be changed now.'; end if;
  return jsonb_build_object('provider', sh.provider, 'sb_order', sh.sb_order, 'courier', sh.courier,
    'courier_id', v.delivery_quote->>'courier_id', 'info', public.money_quote_info_paid(v.id));
end $$;
