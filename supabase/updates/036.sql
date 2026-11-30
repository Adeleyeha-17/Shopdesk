-- 036: Fez as a ShopDesk Delivery courier beside Shipbubble. Each shipment remembers which courier has it, and the money
-- function gets the shop's location (to tell the state for Fez) and whether it is a test shop (test courier keys only book
-- for test shops). Run after 035. Safe to run more than once.

alter table public.shipments add column if not exists provider text not null default 'shipbubble';
alter table public.shipments drop constraint if exists shipments_provider_check;
alter table public.shipments add constraint shipments_provider_check check (provider in ('shipbubble', 'fez'));

create or replace function public.money_quote_info(p_order bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); s public.shops; st public.settings;
begin
  select * into st from public.settings where id = 1;
  if not st.delivery_on then raise exception 'ShopDesk Delivery isn''t on yet.'; end if;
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
      'sells', s.sells, 'location', s.location, 'test', s.pay_test, 'email', (select email from auth.users where id = s.owner_id)),
    'items', (select jsonb_agg(jsonb_build_object('name', i.name, 'price', i.price, 'qty', i.qty) order by i.id) from public.order_items i where i.order_id = o.id),
    'margin', (select delivery_margin from public.settings where id = 1))
  from public.orders o join public.shops s on s.id = o.shop_id where o.id = p_order;
$$;

-- The courier is booked: save it (with which courier has it), and the order goes out with the courier.
create or replace function public.money_save_shipment(p_order bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v public.orders := public.owned_order(p_order); v_eta timestamptz;
begin
  if v.status <> 'paid' then raise exception 'Only paid orders can be booked.'; end if;
  v_eta := least(greatest(coalesce((p->>'eta')::timestamptz, now() + interval '2 days'), now() + interval '1 hour'), now() + interval '14 days');
  insert into public.shipments (order_id, shop_id, sb_order, provider, courier, status, tracking_url, tracking_code, cost, price)
  values (v.id, v.shop_id, p->>'sb_order', case when p->>'provider' = 'fez' then 'fez' else 'shipbubble' end,
    left(coalesce(p->>'courier', ''), 80), left(coalesce(p->>'status', 'pending'), 40),
    left(p->>'tracking_url', 300), left(p->>'tracking_code', 80), greatest(coalesce((p->>'cost')::int, 0), 0),
    coalesce((v.delivery_quote->>'price')::int, v.delivery_fee, 0));
  update public.orders set status = 'out', out_at = now(), rider_name = left(coalesce(p->>'courier', 'Courier'), 60),
    rider_phone = left(coalesce(p->>'courier_phone', ''), 20), deliver_by = v_eta, confirmed_at = coalesce(confirmed_at, now())
  where id = v.id;
end $$;

revoke all on function public.money_quote_info_paid(bigint) from public, anon, authenticated;
