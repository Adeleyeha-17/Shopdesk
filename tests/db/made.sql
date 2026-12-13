\set ON_ERROR_STOP off
\set QUIET on
\pset tuples_only on
\pset format unaligned
-- Made to order: a product ready a set number of days after payment, and the longer time a paid order has to go out.
reset role;
insert into auth.users values ('da000000-0000-4000-8000-000000000001', 'tailor@example.com'), ('da000000-0000-4000-8000-000000000002', 'ngozi@example.com')
  on conflict do nothing;
set role authenticated; set request.jwt.claim.sub = 'da000000-0000-4000-8000-000000000001';
insert into shops (owner_id, name, slug, bank, account_number, account_name, whatsapp, sells, location)
  values (auth.uid(), 'Stitch House', 'stitchhouse', 'OPay', '0123456781', 'STITCH HOUSE', '08031114444', 'Made-to-measure dresses', 'Yaba, Lagos');
reset role;
update shops set status = 'active', pickup_address = '5 Herbert Macaulay Way, Yaba, Lagos' where slug = 'stitchhouse';
update settings set online_pay_on = true where id = 1;
select id as sid from shops where slug = 'stitchhouse' \gset
set role authenticated; set request.jwt.claim.sub = 'da000000-0000-4000-8000-000000000001';
\echo M1 a made-to-order product keeps its days; out of range is refused (expect 10, then the error twice):
select save_product(null, ('{"name":"Ankara gown","price":25000,"stock":10,"photo_path":"' || my_shop_id() || '/g.jpg","make_days":10}')::jsonb) as gown \gset
select make_days from products where id = :'gown';
select save_product(null, ('{"name":"Bad","price":100,"stock":1,"photo_path":"' || my_shop_id() || '/b.jpg","make_days":0}')::jsonb);
select save_product(null, ('{"name":"Bad","price":100,"stock":1,"photo_path":"' || my_shop_id() || '/b.jpg","make_days":31}')::jsonb);
select save_product(null, ('{"name":"Head tie","price":5000,"stock":10,"photo_path":"' || my_shop_id() || '/h.jpg"}')::jsonb) as tie \gset
\echo M2 an edit that leaves it out keeps it; null makes it ready now (expect 10, then null):
select save_product(:'gown', '{"name":"Ankara gown","price":25000}') \g /dev/null
select make_days from products where id = :'gown';
select save_product(:'tie', '{"name":"Head tie","price":5000,"make_days":null}') \g /dev/null
select coalesce(make_days::text, 'null') from products where id = :'tie';
\echo M3 customers see it on the shop page (expect 10):
set role anon;
select p->>'make_days' from jsonb_array_elements(get_storefront('stitchhouse')->'products') p where p->>'name' = 'Ankara gown';
\echo M4 an order with a ready-now item and a made-to-order one waits for the longest (expect 10, and 10 on the order page):
reset role; set role authenticated; set request.jwt.claim.sub = 'da000000-0000-4000-8000-000000000002';
select place_order('stitchhouse', '{"name":"Ngozi Eze","phone":"08035551111","mode":"delivery","address":"2 Herbert Street, Yaba","area":"Yaba"}',
  jsonb_build_array(jsonb_build_object('product_id', :'gown', 'qty', 1), jsonb_build_object('product_id', :'tie', 'qty', 1)))->>'token' as t \gset
reset role;
select make_days from orders where public_token = :'t';
select get_order_public(:'t')->>'make_days';
select id as o from orders where public_token = :'t' \gset
\echo M5 send_days: 5 for ready now and short waits, the days plus 2 for longer ones (expect 5, 5, 12, 32):
select send_days(null) || ', ' || send_days(3) || ', ' || send_days(10) || ', ' || send_days(30);
\echo M6 paid online 6 days ago, made to order in 10: not cancelled, no warning yet (expect paid, 0 late alerts):
update orders set delivery_fee = 1000, confirmed_at = now() where id = :o;
select money_start_payment(:'t'::uuid, 'SDMO-0001') as r \gset
update online_payments set provider = 'flutterwave', split = true, gateway_id = 'FWMO1' where reference = 'SDMO-0001';
select money_paid('SDMO-0001', ((((:'r'::jsonb)->>'amount')::int + ((:'r'::jsonb)->>'fee')::int + ((:'r'::jsonb)->>'service')::int) * 100)::bigint) \g /dev/null
update orders set paid_at = now() - interval '6 days' where id = :o;
select money_tidy() \g /dev/null
select status from orders where id = :o;
select count(*) || ' late alerts' from notifications where order_id = :o and kind = 'late';
\echo M7 paid 10 days ago: warned to send it by day 12 (expect paid, 1 late alert):
update orders set paid_at = now() - interval '10 days' where id = :o;
select money_tidy() \g /dev/null
select status from orders where id = :o;
select count(*) || ' late alert' from notifications where order_id = :o and kind = 'late';
\echo M8 paid 13 days ago: cancelled and refunded, the message names 12 days (expect cancelled|not_sent, the alert):
update orders set paid_at = now() - interval '13 days' where id = :o;
select money_tidy() \g /dev/null
select status || '|' || cancel_reason from orders where id = :o;
select body from notifications where order_id = :o and kind = 'cancelled' and user_id = 'da000000-0000-4000-8000-000000000001';
