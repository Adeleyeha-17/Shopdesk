-- 049: Flutterwave is the only way to pay online (Paystack and Monnify removed). Run after 048.
alter table public.settings drop constraint if exists settings_pay_gateways_check;
update public.settings set pay_gateways = '{flutterwave}';
alter table public.settings alter column pay_gateways set default '{flutterwave}';
alter table public.settings add constraint settings_pay_gateways_check
  check (pay_gateways <@ array['flutterwave']::text[] and cardinality(pay_gateways) >= 1);

create or replace function public.online_fee(p_base int) returns int
language plpgsql immutable set search_path = public as $$
declare b numeric := coalesce(p_base, 0); f int := 0; fw int;
begin
  if b <= 0 then return 0; end if;
  for i in 1..3 loop
    fw := case when b + f < 10000 and ceil(b * 10000 / 9785) < 10000 then ceil(b * 10000 / 9785)::int - p_base
      when ceil((b + 50) * 10000 / 9785) <= 100000 then ceil((b + 50) * 10000 / 9785)::int - p_base
      else 2200 end;
    f := fw;
  end loop;
  return f;
end $$;

create or replace function public.order_money(p_token uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'online', (st.online_pay_on or s.pay_test) and s.status = 'active' and s.bank <> 'Other bank' and s.account_number ~ '^[0-9]{10}$'
      and o.status in ('awaiting', 'part') and not (o.mode = 'delivery' and o.delivery_paid_by = 'customer' and o.delivery_fee is null),
    'fee', case when st.paystack_fee_by = 'customer' then public.online_fee(st.online_service_fee +
      o.items_total + case when o.delivery_paid_by = 'customer' then coalesce(o.delivery_fee, 0) else 0 end - o.amount_paid) else 0 end,
    'service', st.online_service_fee,
    'gateways', st.pay_gateways,
    'online_only', o.delivery_by = 'shopdesk' or public.shop_debt_left(s.id) > 0,
    'wait', (st.delivery_on or s.pay_test) and o.mode = 'delivery' and o.delivery_by <> 'shopdesk' and o.confirmed_at is null and o.status = 'awaiting',
    'delivery_by', o.delivery_by,
    'courier', o.delivery_quote->>'name',
    'shipment', (select jsonb_build_object('courier', sh.courier, 'status', sh.status, 'tracking_url', sh.tracking_url, 'tracking_code', sh.tracking_code,
        'steps', sh.steps, 'rider', sh.rider) from public.shipments sh where sh.order_id = o.id),
    'refunds', coalesce((select jsonb_agg(jsonb_build_object('amount', r.amount, 'status', r.status, 'at', coalesce(r.sent_at, r.created_at)) order by r.id)
      from public.refunds r where r.order_id = o.id), '[]'::jsonb))
  from public.orders o join public.shops s on s.id = o.shop_id cross join public.settings st where o.public_token = p_token and st.id = 1;
$$;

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
    'gateways', st.pay_gateways,
    'test', s.pay_test)
  from public.orders o join public.shops s on s.id = o.shop_id cross join public.settings st where o.pay_token = p_pay and st.id = 1;
$$;
