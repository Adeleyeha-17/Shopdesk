\set ON_ERROR_STOP off
\set QUIET on
\pset tuples_only on
\pset format unaligned
-- Refunds that go back by themselves (orders paid online), what the shop owes back, late orders and couriers.
-- A shop can't cancel a paid order: refunds come from problems (a bad, wrong or missing item) or from not sending it.
reset role;
insert into auth.users values ('d9000000-0000-4000-8000-000000000001', 'refundshop@example.com'), ('d9000000-0000-4000-8000-000000000002', 'bola@example.com'),
  ('d9000000-0000-4000-8000-000000000009', 'refundboss@example.com') on conflict do nothing;
insert into admins values ('d9000000-0000-4000-8000-000000000009') on conflict do nothing;
set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
insert into shops (owner_id, name, slug, bank, account_number, account_name, whatsapp, sells, location)
  values (auth.uid(), 'Kicks Corner', 'kickscorner', 'OPay', '0123456780', 'KICKS CORNER', '08031113333', 'Shoes', 'Ikeja, Lagos');
insert into products (shop_id, name, price, stock, photo_path) values (my_shop_id(), 'Sneakers', 10000, 20, 'x/s.jpg');
reset role;
update shops set status = 'active', pickup_address = '3 Allen Avenue, Ikeja, Lagos' where slug = 'kickscorner';
update settings set online_pay_on = true where id = 1;
select id as pid from products where name = 'Sneakers' \gset
select id as sid from shops where slug = 'kickscorner' \gset

-- a delivery order for one pair (₦10,000 + ₦1,000 delivery), paid online through Flutterwave with the shop share split off
create function pg_temp.paid_order(p_ref text) returns bigint language plpgsql as $$
declare t text; o bigint; r jsonb;
begin
  perform set_config('request.jwt.claim.sub', 'd9000000-0000-4000-8000-000000000002', false);
  t := public.place_order('kickscorner', '{"name":"Bola Ade","phone":"08035550000","mode":"delivery","address":"9 Toyin Street, Ikeja","area":"Ikeja"}',
    jsonb_build_array(jsonb_build_object('product_id', (select id from public.products where name = 'Sneakers'), 'qty', 1)))->>'token';
  select id into o from public.orders where public_token = t::uuid;
  update public.orders set delivery_fee = 1000, confirmed_at = now() where id = o;
  r := public.money_start_payment(t::uuid, p_ref);
  update public.online_payments set provider = 'flutterwave', split = true, gateway_id = 'FW' || p_ref where reference = p_ref;
  perform public.money_paid(p_ref, (((r->>'amount')::int + (r->>'fee')::int + (r->>'service')::int) * 100)::bigint);
  perform set_config('request.jwt.claim.sub', '', false);
  return o;
end $$;

select pg_temp.paid_order('SDRF-0001') as o1 \gset
\echo R1 a shop cannot cancel an order once it is paid (expect the error, and the order still paid):
set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select cancel_order(:o1, 'out_of_stock', '');
reset role;
select status from orders where id = :o1;
\echo R1b not sent within 7 days: cancelled, the stock is back, all 11000 goes back to the customer and the shop owes it (expect cancelled|not_sent, 20, 11000|11000|due, 11000, the message to the shop):
update orders set paid_at = now() - interval '8 days' where id = :o1;
select money_tidy() \g /dev/null
select status || '|' || cancel_reason from orders where id = :o1;
select stock from products where id = :'pid';
select amount || '|' || shop_part || '|' || status from refunds where order_id = :o1;
select shop_debt_left(:'sid');
select body from shop_messages where shop_id = :'sid' order by id desc limit 1;
\echo R1c the customer hears it was cancelled (expect the alert):
select body from notifications where order_id = :o1 and kind = 'cancelled' and user_id = 'd9000000-0000-4000-8000-000000000002';
\echo R2 while the shop owes, its customers pay online only: on the shop page and on a new order (expect true, then true); the shop sees what it owes (expect 11000):
set role anon; select money_switches('kickscorner')->>'owes';
reset role; set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000002';
select place_order('kickscorner', '{"name":"Bola Ade","phone":"08035550000","mode":"pickup"}', jsonb_build_array(jsonb_build_object('product_id', :'pid', 'qty', 1)))->>'token' as tpick \gset
set role anon; select order_money(:'tpick')->>'online_only';
reset role; set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select my_shop_debt()->>'left';
\echo R2b nobody but the database can start a refund or send one (expect permission denied twice):
select refund_online(:o1, 100, 'x');
select money_tidy();
reset role;
\echo R3 the next online sale pays it off: 11000 is kept from the shop share and it owes nothing after (expect 11000, 0, false):
select pg_temp.paid_order('SDRF-0002') as o2 \gset
select debt_part from online_payments where reference = 'SDRF-0002';
select shop_debt_left(:'sid');
set role anon; select money_switches('kickscorner')->>'owes';
reset role;
\echo R4 a problem on that order: the shop answers Refund, which goes back by itself; more than was paid online is refused (expect the limit, then 5000|5000|due, true, the customer alert, 5000 owed):
update orders set status = 'delivered', done_at = now(), received_by = 'shop' where id = :o2;
select public_token as t2 from orders where id = :o2 \gset
set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000002';
select report_problem(:'t2', 'other', 'The sole came off on the first day.');
set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select answer_problem(:o2, 'refund', 'Sorry about that', 999999);
select answer_problem(:o2, 'refund', 'Sorry about that', 5000);
reset role;
select amount || '|' || shop_part || '|' || status from refunds where order_id = :o2;
select refund_auto from problems where order_id = :o2;
select body from notifications where order_id = :o2 and kind = 'problem_answer';
select shop_debt_left(:'sid');
\echo R5 you decide another problem for the customer: the refund goes back now and the shop is never paused for it; above what can go back is refused (expect the limit, then shopdesk|t|f, 3000 owed (the 5000 from R4 came off this sale), both alerts):
select pg_temp.paid_order('SDRF-0003') as o3 \gset
update orders set status = 'delivered', done_at = now(), received_by = 'shop' where id = :o3;
select public_token as t3 from orders where id = :o3 \gset
set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000002';
select report_problem(:'t3', 'other', 'It never came, the rider said it did.');
reset role; update problems set created_at = now() - interval '3 days' where order_id = :o3;
select id as pr3 from problems where order_id = :o3 \gset
set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000009';
select admin_decide_problem(:pr3, 'customer', 'Rider never delivered', 50000);
select admin_decide_problem(:pr3, 'customer', 'Rider never delivered', 3000);
reset role;
select owed_cleared_by || '|' || refund_auto || '|' || shop_owes(:'sid') from problems where order_id = :o3;
select shop_debt_left(:'sid');
select body from notifications where order_id = :o3 and kind = 'decided' order by user_id;
\echo R6 an order paid to the shop account cannot be cancelled once paid either (expect the error):
set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000002';
select place_order('kickscorner', '{"name":"Bola Ade","phone":"08035550000","mode":"pickup"}', jsonb_build_array(jsonb_build_object('product_id', :'pid', 'qty', 1)))->>'token' as t4 \gset
reset role; select id as o4 from orders where public_token = :'t4' \gset
set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select confirm_payment(:o4, 'tap', null) \g /dev/null
select cancel_order(:o4, 'out_of_stock', '');
reset role;
\echo R7 a paid delivery order not sent: warned once at 5 days, cancelled and refunded at 7 (expect 1, the warning, 0, then 1, cancelled|not_sent, 11000, the customer alert):
select pg_temp.paid_order('SDRF-0005') as o5 \gset
update orders set paid_at = now() - interval '6 days' where id = :o5;
select money_tidy();
select title || '|' || left(body, 22) from notifications where order_id = :o5 and kind = 'late';
select money_tidy();
update orders set paid_at = now() - interval '8 days' where id = :o5;
select money_tidy();
select status || '|' || cancel_reason from orders where id = :o5;
select sum(amount) from refunds where order_id = :o5;
select body from notifications where order_id = :o5 and kind = 'cancelled' and user_id = 'd9000000-0000-4000-8000-000000000002';
\echo R8 a courier booked a day ago and not picked up: the shop and you are told once (expect 1, the shop alert, the admin alert, then 0):
select pg_temp.paid_order('SDRF-0006') as o6 \gset
update orders set status = 'out', out_at = now(), rider_name = 'GIG Logistics', delivery_by = 'shopdesk' where id = :o6;
insert into shipments (order_id, shop_id, sb_order, courier, status, provider, created_at) values (:o6, :'sid', 'SB0006', 'GIG Logistics', 'rider_assigned', 'shipbubble', now() - interval '25 hours');
select money_tidy();
select title from notifications where order_id = :o6 and kind = 'courier_late' and user_id = 'd9000000-0000-4000-8000-000000000001';
select title from notifications where kind = 'courier_late' and user_id = 'd9000000-0000-4000-8000-000000000009';
select money_tidy();
\echo R9 the customer hears each step once: picked up, then out for delivery (expect 2 alerts, in order):
select money_ship_update('SB0006', '{"status":"picked_up"}') \g /dev/null
select money_ship_update('SB0006', '{"status":"picked_up"}') \g /dev/null
select money_ship_update('SB0006', '{"status":"in_transit"}') \g /dev/null
select money_ship_update('SB0006', '{"status":"out_for_delivery"}') \g /dev/null
select body from notifications where order_id = :o6 and kind = 'courier' order by id;
\echo R10 the courier sends a parcel back: the order is back with the shop to book again, and both hear it (expect paid|t, 0 shipments, the shop alert, the customer alert):
select pg_temp.paid_order('SDRF-0007') as o7 \gset
update orders set status = 'out', out_at = now(), rider_name = 'GIG Logistics', delivery_by = 'shopdesk' where id = :o7;
insert into shipments (order_id, shop_id, sb_order, courier, status, provider) values (:o7, :'sid', 'SB0007', 'GIG Logistics', 'pending', 'shipbubble');
select money_ship_update('SB0007', '{"status":"returned"}') \g /dev/null
select status || '|' || (back_at is not null) from orders where id = :o7;
select count(*) from shipments where order_id = :o7;
select title || '|' || body from notifications where order_id = :o7 and kind = 'delivery_cancelled';
select body from notifications where order_id = :o7 and kind = 'delivery_moved';
-- a ShopDesk Delivery order: ₦10,000 + ₦3,500 delivery, all paid online, items packed
create function pg_temp.paid_sd(p_ref text) returns bigint language plpgsql as $$
declare t text; o bigint; r jsonb;
begin
  -- (older orders moved back an hour, so the limit on orders a minute doesn't stop this one)
  update public.orders set created_at = created_at - interval '1 hour' where customer_id = 'd9000000-0000-4000-8000-000000000002';
  perform set_config('request.jwt.claim.sub', 'd9000000-0000-4000-8000-000000000002', false);
  t := public.place_order('kickscorner', '{"name":"Bola Ade","phone":"08035550000","mode":"delivery","address":"9 Toyin Street, Ikeja","area":"Ikeja"}',
    jsonb_build_array(jsonb_build_object('product_id', (select id from public.products where name = 'Sneakers'), 'qty', 1)))->>'token';
  select id into o from public.orders where public_token = t::uuid;
  update public.orders set delivery_fee = 3500, delivery_by = 'shopdesk', delivery_quote = '{"courier_id":"kwik","service_code":"std","name":"Kwik","price":3500}',
    confirmed_at = now() where id = o;
  r := public.money_start_payment(t::uuid, p_ref);
  update public.online_payments set provider = 'flutterwave', split = true, gateway_id = 'FW' || p_ref where reference = p_ref;
  perform public.money_paid(p_ref, (((r->>'amount')::int + (r->>'fee')::int + (r->>'service')::int) * 100)::bigint);
  update public.order_items set packed = true where order_id = o;
  perform set_config('request.jwt.claim.sub', '', false);
  return o;
end $$;
update settings set delivery_on = true where id = 1;
\echo R11 ShopDesk never pays for delivery out of pocket. Paid 3500 for delivery: that is the most a courier can cost (expect 3500, 3500):
select pg_temp.paid_sd('SDRF-0008') as o8 \gset
select delivery_part from online_payments where reference = 'SDRF-0008';
set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select money_book_info(:o8)->>'budget';
\echo R11b booked for 3000, then the courier cancels before pickup: the money comes back off it (expect out|3000, then paid|0, budget 3500):
select money_save_shipment(:o8, '{"sb_order":"SB0008","courier":"Kwik","cost":3000}');
set request.jwt.claim.sub = '';
select status || '|' || courier_spent from orders where id = :o8;
select money_ship_update('SB0008', '{"status":"cancelled"}') \g /dev/null
select status || '|' || courier_spent from orders where id = :o8;
set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select money_book_info(:o8)->>'budget';
\echo R11c booked again for 3200 and the courier brings it back: that money stays spent, so only 300 is left for a courier, and the shop is told to use its own rider (expect paid|3200, 300, the shop alert):
select money_save_shipment(:o8, '{"sb_order":"SB0009","courier":"Kwik","cost":3200}');
set request.jwt.claim.sub = '';
select money_ship_update('SB0009', '{"status":"returned"}') \g /dev/null
select status || '|' || courier_spent from orders where id = :o8;
set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select money_book_info(:o8)->>'budget';
set request.jwt.claim.sub = '';
select body from notifications where order_id = :o8 and kind = 'delivery_cancelled' order by id desc limit 1;
\echo R11d all of it spent: ShopDesk Delivery refuses, the shop sends it itself (expect the error):
update orders set courier_spent = 3500 where id = :o8;
set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select money_book_info(:o8);
set request.jwt.claim.sub = '';
update orders set courier_spent = 3200 where id = :o8;
\echo R11e not sent in 7 days after that: the customer gets back all but the 3200 spent on the courier; ShopDesk covers its unspent 300, the shop owes the 10000 that went to it (expect cancelled, 10300|10000):
update orders set paid_at = now() - interval '8 days', back_at = now() - interval '8 days' where id = :o8;
select money_tidy() \g /dev/null
select status from orders where id = :o8;
select sum(amount) || '|' || sum(shop_part) from refunds where order_id = :o8;
\echo R11f delivered, then a bad item refunded in full: delivery was spent, so the shop owes it all (expect 13500|13500):
select pg_temp.paid_sd('SDRF-0010') as o10 \gset
set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select money_save_shipment(:o10, '{"sb_order":"SB0010","courier":"Kwik","cost":3500}');
set request.jwt.claim.sub = '';
select money_ship_update('SB0010', '{"status":"completed"}') \g /dev/null
select refund_online(:o10, null, 'bad item') \g /dev/null
select sum(amount) || '|' || sum(shop_part) from refunds where order_id = :o10;
\echo R11g a refund of only the items, before booking: ShopDesk still has the delivery money, and covers none of the items (expect 10000|10000), then the rest is delivery it still has (expect 3500|0):
select pg_temp.paid_sd('SDRF-0011') as o11 \gset
select refund_online(:o11, 10000, 'part') \g /dev/null
select amount || '|' || shop_part from refunds where order_id = :o11;
select refund_online(:o11, null, 'rest') \g /dev/null
select amount || '|' || shop_part from refunds where order_id = :o11 order by id desc limit 1;
update settings set delivery_on = false where id = 1;
\echo R12 the money function says how a refund went: the customer hears when it is sent; a failed one alerts you, and you can try it again (expect the customer alert, the admin alert, then due):
update refunds set status = 'sending' where order_id = :o2;
select money_refund_sent((select id from refunds where order_id = :o2), true);
select title || '|' || body from notifications where order_id = :o2 and kind = 'refund';
update refunds set status = 'sending' where order_id = :o3;
select money_refund_sent((select id from refunds where order_id = :o3), false, 'Insufficient balance');
select title from notifications where user_id = 'd9000000-0000-4000-8000-000000000009' and title like 'Refund failed%';
select id as rf3 from refunds where order_id = :o3 \gset
set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000009';
select admin_retry_refund(:rf3);
reset role; select status from refunds where order_id = :o3;
\echo R13 the customer order page shows the refund (expect 5000|done):
set role anon; select r->>'amount' || '|' || (r->>'status') from jsonb_array_elements(order_money(:'t2')->'refunds') r;
reset role;
update settings set online_pay_on = false where id = 1;
\echo R14 a shop that owes and has had nothing taken off its sales for 14 days is reminded, and the admin told (expect the shop alert, the admin alert):
select id as rshop from shops where owner_id = 'd9000000-0000-4000-8000-000000000001' \gset
select shop_debt_left(:'rshop') > 0 as owes;
update shop_debts set created_at = now() - interval '15 days' where shop_id = :'rshop';
update online_payments set paid_at = now() - interval '15 days' where shop_id = :'rshop' and debt_part > 0;
select money_tidy() \g /dev/null
select title || '|' || body from notifications where user_id = 'd9000000-0000-4000-8000-000000000001' and kind = 'debt_due';
select title from notifications where user_id = 'd9000000-0000-4000-8000-000000000009' and kind = 'debt_due';
\echo R14a not again within 7 days (expect 1):
select money_tidy() \g /dev/null
select count(*) from notifications where user_id = 'd9000000-0000-4000-8000-000000000001' and kind = 'debt_due';
\echo R14b the shop pays it off online: it clears oldest first, the shop hears, and the reminder stops (expect paid, left 0, the shop alert, 0):
set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select (money_start_debt_payment('SDDTEST-0001')->>'amount')::int as owed \gset
set request.jwt.claim.sub = '';
select money_debt_paid('SDDTEST-0001', :owed * 100)->>'left' as left;
select money_debt_paid('SDDTEST-0001', :owed * 100)->>'already' as again;
select shop_debt_left(:'rshop');
select title || '|' || body from notifications where user_id = 'd9000000-0000-4000-8000-000000000001' and kind = 'debt_paid';
select count(*) from shop_debts where shop_id = :'rshop' and cleared_at is null;
\echo R14c owing nothing, no payment starts (expect the error):
set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select money_start_debt_payment('SDDTEST-0002');
set request.jwt.claim.sub = '';
\echo R14d the admin records a transfer: part of it, then too much is refused, then the rest (expect 1500, the error, 0):
insert into shop_debts (shop_id, amount, reason) values (:'rshop', 4000, 'test debt');
set role authenticated; set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000009';
select admin_debt_paid(:'rshop', 2500);
select admin_debt_paid(:'rshop', 5000);
select admin_debt_paid(:'rshop', 1500);
\echo R14e a shop does not record its own transfer (expect Not allowed):
set request.jwt.claim.sub = 'd9000000-0000-4000-8000-000000000001';
select admin_debt_paid(:'rshop', 100);
reset role; set request.jwt.claim.sub = '';
