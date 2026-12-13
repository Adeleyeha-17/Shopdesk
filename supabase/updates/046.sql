-- 046: made to order. A shop can mark a product "made to order, ready in N days" (1 to 30).
--   * Customers see the wait on the product and at checkout, before they pay.
--   * The order keeps the longest wait of its items. A paid delivery order then has that many days plus 2 to go out
--     (never less than the usual 5) before it's cancelled and refunded; the shop is warned 2 days before.
-- Run after 045. Safe to run more than once.
alter table public.products add column if not exists make_days integer check (make_days between 1 and 30);
alter table public.orders add column if not exists make_days integer check (make_days between 1 and 30);

create or replace function public.send_days(p_make int) returns int language sql immutable as $$
  select greatest(5, coalesce(p_make, 0) + 2);
$$;

create or replace function public.money_tidy() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; v_back int;
begin
  perform set_config('shopdesk.system', 'on', true);
  for r in
    select o.id, o.late_warned_at, s.owner_id, public.order_code(s.order_prefix, o.id) as code, greatest(o.paid_at, coalesce(o.back_at, o.paid_at)) as since,
      o.courier_spent as spent, public.send_days(o.make_days) as days
    from public.orders o join public.shops s on s.id = o.shop_id
    where o.status = 'paid' and o.mode = 'delivery' and o.paid_at is not null
      and greatest(o.paid_at, coalesce(o.back_at, o.paid_at)) < now() - make_interval(days => public.send_days(o.make_days) - 2)
      and not exists (select 1 from public.shipments sh where sh.order_id = o.id)
      and public.order_refund_room(o.id) > 0
      and not exists (select 1 from public.payments pm where pm.order_id = o.id and pm.method <> 'online')
  loop
    if r.since < now() - make_interval(days => r.days) then
      perform public.restock(array[r.id]);
      update public.orders set status = 'cancelled', done_at = now(), cancel_reason = 'not_sent' where id = r.id;
      -- delivery money already spent on a courier that brought it back doesn't go back
      v_back := public.refund_online(r.id, greatest(public.order_refund_room(r.id) - r.spent, 0), 'not sent in ' || r.days || ' days');
      perform public.notify(r.owner_id, r.id, 'cancelled', r.code || ' cancelled', 'Not sent within ' || r.days || ' days. ' || public.naira(v_back)
        || ' went back to the customer and comes off your next online sales.', '/?order=' || r.id || '#orders');
      insert into public.audit_log (actor, action, shop_id, detail)
      select null, 'auto_cancel', o.shop_id, left(r.code || ': paid but not sent in ' || r.days || ' days. Cancelled and ' || public.naira(v_back) || ' refunded.', 300)
      from public.orders o where o.id = r.id;
      n := n + 1;
    elsif r.late_warned_at is null or r.late_warned_at < r.since then
      perform public.notify(r.owner_id, r.id, 'late', 'Send ' || r.code || ' now', 'It''s paid. Send it by ' || public.lagos_time(r.since + make_interval(days => r.days))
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
      'text', count(*) || case when count(*) = 1 then ' paid order hasn''t' else ' paid orders haven''t' end || ' been sent, 2 days or less before it''s cancelled')
    from public.orders o join public.shops s on s.id = o.shop_id where o.status = 'paid' and o.paid_at < now() - make_interval(days => public.send_days(o.make_days) - 2) group by s.id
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

create or replace function public.get_storefront(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'shop', jsonb_build_object('name', s.name, 'slug', s.slug, 'bank', s.bank, 'account_number', s.account_number, 'account_name', s.account_name,
      'allow_part_payment', s.allow_part_payment, 'delivery_paid_by', s.delivery_paid_by, 'verified', s.verify_status = 'verified',
      'banner', case when s.banner <> '' and (s.banner_until is null or s.banner_until >= (now() at time zone 'Africa/Lagos')::date) then s.banner end,
      'has_coupons', exists (select 1 from public.coupons c where c.shop_id = s.id and c.active
        and (c.ends_on is null or c.ends_on >= (now() at time zone 'Africa/Lagos')::date))) || public.shop_rating(s.id),
    'products', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'price', p.price, 'sale_price', p.sale_price, 'stock', p.stock,
        'photo_path', p.photo_path, 'option_label', p.option_label, 'description', p.description, 'make_days', p.make_days,
        'options', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'price', o.price, 'sale_price', o.sale_price, 'stock', o.stock)
          order by o.sort_order, o.created_at) from public.product_options o where o.product_id = p.id), '[]'::jsonb)) order by p.created_at desc)
      from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin), '[]'::jsonb))
  from public.shops s where s.slug = lower(p_slug) and public.shop_open(s) and not public.shop_owes(s.id);
$$;

create or replace function public.save_product(p_product uuid, p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_shop uuid := public.my_shop_id(); v public.products; v_opts jsonb := coalesce(nullif(p->'options', 'null'::jsonb), '[]'::jsonb); o jsonb;
  v_name text := trim(coalesce(p->>'name', '')); v_photo text := trim(coalesce(p->>'photo_path', ''));
  v_label text := trim(coalesce(p->>'option_label', '')); v_price int; v_sale int; v_stock int; v_low int; v_desc text; v_make int;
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
  v_make := case when p ? 'make_days' then public.json_int(p->'make_days') else v.make_days end;
  if v_make is not null and v_make not between 1 and 30 then raise exception 'Made to order: enter from 1 to 30 days.'; end if;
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
    insert into public.products (shop_id, name, description, price, sale_price, stock, low_at, photo_path, option_label, make_days)
    values (v_shop, v_name, v_desc, v_price, v_sale, v_stock, v_low, v_photo, v_label, v_make) returning * into v;
  else
    update public.products set name = v_name, description = v_desc, make_days = v_make, photo_path = v_photo, low_at = v_low, option_label = v_label, sale_price = v_sale,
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

create or replace function public.place_order(p_slug text, p_customer jsonb, p_items jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_shop public.shops; v_order public.orders; v_item jsonb; v_prod public.products; v_opt public.product_options; v_qty int; v_total int := 0;
  v_mode text; v_price int; v_full int; v_addr text; v_lat float8; v_lng float8; v_area text; v_source text;
  v_note text; v_coupon public.coupons; v_discount int := 0; v_make int;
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
    v_make := greatest(v_make, v_prod.make_days);
  end loop;
  -- a discount code, checked on the real prices; items_total is what's left after it
  if char_length(trim(coalesce(p_customer->>'coupon', ''))) > 0 then
    perform 1 from public.coupons where shop_id = v_shop.id and code = upper(regexp_replace(p_customer->>'coupon', '\s', '', 'g')) for update;
    v_coupon := public.coupon_for(v_shop.id, p_customer->>'coupon', v_total, auth.uid());
    v_discount := public.coupon_discount(v_coupon, v_total);
  end if;
  update public.orders set items_total = v_total - v_discount, discount = v_discount, coupon_id = v_coupon.id, coupon_code = coalesce(v_coupon.code, ''),
    make_days = v_make
  where id = v_order.id;
  perform public.notify(v_shop.owner_id, v_order.id, 'new_order', 'New order ' || public.order_code(v_shop.order_prefix, v_order.id),
    v_order.customer_name || ' · ' || public.naira(v_total - v_discount) || case when v_mode = 'pickup' then ' · pick-up' else '' end
      || case when v_note <> '' then ' · note' else '' end, '/?order=' || v_order.id || '#orders');
  insert into public.receipt_emails (order_id, kind) values (v_order.id, 'placed') on conflict do nothing;
  return jsonb_build_object('order_id', v_order.id, 'token', v_order.public_token, 'items_total', v_total - v_discount, 'discount', v_discount,
    'delivery_pending', v_mode = 'delivery' and v_shop.delivery_paid_by = 'customer');
end $$;

create or replace function public.get_order_public(p_token uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('order_id', o.id, 'status', o.status, 'mode', o.mode, 'items_total', o.items_total, 'delivery_fee', o.delivery_fee,
    'delivery_paid_by', o.delivery_paid_by, 'amount_paid', o.amount_paid, 'customer_says_paid', o.customer_says_paid,
    'created_at', o.created_at, 'confirmed_at', o.confirmed_at, 'paid_at', o.paid_at, 'out_at', o.out_at, 'deliver_by', o.deliver_by,
    'received_at', o.received_at, 'received_by', o.received_by, 'done_at', o.done_at, 'make_days', o.make_days,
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
        'description', p.description, 'make_days', p.make_days,
        'options', (select coalesce(jsonb_agg(jsonb_build_object('name', o.name, 'price', o.price, 'sale_price', o.sale_price, 'stock', o.stock) order by o.sort_order), '[]'::jsonb)
          from public.product_options o where o.product_id = p.id)) order by p.created_at desc), '[]'::jsonb) from public.products p where p.shop_id = s.id),
    'reports', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'reason', r.reason, 'contact', r.contact, 'created_at', r.created_at, 'resolved_at', r.resolved_at, 'resolved_note', r.resolved_note)
        order by r.created_at desc), '[]'::jsonb) from public.reports r where r.shop_id = s.id),
    'plan_payments', (select coalesce(jsonb_agg(jsonb_build_object('amount', pp.amount, 'months', pp.months, 'note', pp.note, 'paid_until', pp.paid_until, 'created_at', pp.created_at)
        order by pp.created_at desc), '[]'::jsonb) from public.plan_payments pp where pp.shop_id = s.id),
    'log', (select coalesce(jsonb_agg(jsonb_build_object('at', a.created_at, 'who', u.email, 'action', a.action, 'detail', a.detail) order by a.created_at desc), '[]'::jsonb)
      from (select * from public.audit_log where shop_id = s.id order by created_at desc limit 50) a left join auth.users u on u.id = a.actor));
end $$;
