\set ON_ERROR_STOP off
\set QUIET on
\pset tuples_only on
\pset format unaligned
-- Pay online and ShopDesk Delivery. The money server function connects as the database owner and says who is asking
-- (request.jwt.claim.sub), so these steps do the same.
reset role;
insert into auth.users values ('c9000000-0000-4000-8000-000000000001', 'moneyshop@example.com'), ('c9000000-0000-4000-8000-000000000002', 'payer@example.com'),
  ('c9000000-0000-4000-8000-000000000003', 'stranger@example.com'), ('c9000000-0000-4000-8000-000000000009', 'moneyboss@example.com') on conflict do nothing;
insert into admins values ('c9000000-0000-4000-8000-000000000009') on conflict do nothing;
set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
insert into shops (owner_id, name, slug, bank, account_number, account_name, whatsapp, sells, location)
  values (auth.uid(), 'Money Bags', 'moneybags', 'OPay', '0123456789', 'MONEY BAGS', '08031112222', 'Bags', 'Yaba, Lagos');
insert into products (shop_id, name, price, stock, photo_path) values (my_shop_id(), 'Leather bag', 10000, 10, 'x/bag.jpg');
\echo M1 the shop sets its pickup address, but not the checked address code (expect permission denied once):
update shops set pickup_address = '5 Herbert Macaulay Way, Yaba, Lagos';
update shops set pickup_code = 123;
reset role; update shops set status = 'active' where slug = 'moneybags';
select id as bag from products where name = 'Leather bag' \gset
set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select place_order('moneybags', '{"name":"Ada Obi","phone":"08035556666","mode":"delivery","address":"12 Adeola Odeku Street, Victoria Island","area":"Victoria Island"}',
  jsonb_build_array(jsonb_build_object('product_id', :'bag', 'qty', 2)))->>'token' as tok \gset
reset role; select id as oid from orders where public_token = :'tok' \gset
\echo M2 both are off at first, and the shop cannot get courier prices yet (expect f f, then an error):
set role anon; select money_switches()->>'online', money_switches()->>'delivery';
reset role; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select money_quote_info(:oid);
\echo M2b a test shop has ShopDesk Delivery while it is off for everyone: its page and its owner see it, others do not, and it gets courier prices (expect t t f, then Herbert):
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000009';
select admin_set_pay_test((select id from shops where slug = 'moneybags'), true) \g /dev/null
set role anon; select money_switches('moneybags')->>'delivery';
reset role; set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001'; select money_switches()->>'delivery';
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000003'; select money_switches()->>'delivery';
reset role; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select left(q->'shop'->>'pickup_address', 9) from money_quote_info(:oid) q;
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000009';
select admin_set_pay_test((select id from shops where slug = 'moneybags'), false) \g /dev/null
select admin_save_settings('{"online_pay_on": true, "delivery_on": true, "delivery_margin": 200}');
\echo M3 now the shop gets what the courier service needs; someone else cannot (expect Order not found):
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select q->'shop'->>'pickup_address', q->'shop'->>'email', q->'order'->>'area', jsonb_array_length(q->'items'), q->>'margin' from money_quote_info(:oid) q;
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000003';
select money_quote_info(:oid);
\echo M4 the prices are kept on the order; a courier not on the list is refused, a listed one sets the fee:
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select money_save_quotes(:oid, '[{"courier_id":"dellyman","service_code":"dellyman","name":"Dellyman","cost":1800,"price":2200,"eta":"2030-01-02T12:00:00Z","token":"tok1"}]');
select money_pick_quote(:oid, 'madeup', 'madeup');
select money_pick_quote(:oid, 'dellyman', 'dellyman')->>'name';
reset role; select delivery_fee, delivery_by, confirmed_at is not null from orders where id = :oid;
\echo M5 the order page: it can be paid online, with ShopDesk Delivery, and the customer sees the card fee and the ShopDesk fee on top (expect 540 and 50):
set role anon; select m->>'online', m->>'delivery_by', m->>'courier', coalesce(m->>'shipment', 'none'), m->>'fee', m->>'service' from order_money(:'tok') m;
\echo M6 only the customer can start paying; they pay goods and delivery plus both fees, and the delivery part goes to ShopDesk (expect an error, then 22200, 2200, 540 and 50):
reset role; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000003';
select money_start_payment(:'tok', 'SDTEST-0001');
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select r->>'amount', r->>'delivery_part', r->>'fee', r->>'service', r->>'email', r->'shop'->>'bank' from money_start_payment(:'tok', 'SDTEST-0002') r;
\echo M7 too little: the order stays unpaid and it all goes back (refund 1, then nothing more), and so for the amount without the fees; the right amount marks the order paid with what was due, once (expect refund 1, refund 0, then 22200, then already):
select money_paid('SDTEST-0002', 100)->>'refund';
select money_paid('SDTEST-0002', 2220000)->>'refund';
select money_paid('SDTEST-0002', 2279000)->>'credited';
select money_paid('SDTEST-0002', 2279000)->>'already';
reset role; select status, amount_paid, (select method from payments where order_id = :oid) from orders where id = :oid;
\echo M7b a second payment for the paid order: nothing more is credited and all of it goes back; the shop owes back the share it got (expect 0, 22200, due, 20000 and the message to the shop):
reset role; insert into online_payments (reference, order_id, shop_id, amount, delivery_part, provider, split) select 'SDTEST-0099', id, shop_id, 22200, 2200, 'flutterwave', true from orders where id = :oid;
select r->>'credited', r->>'refund' from money_paid('SDTEST-0099', 2220000) r;
select refund_status from online_payments where reference = 'SDTEST-0099';
select amount from shop_debts where reference = 'SDTEST-0099';
select body from shop_messages where shop_id = (select shop_id from orders where id = :oid) order by id desc limit 1;
\echo M7c the refund went through: the customer is told; one that fails alerts you instead (expect the customer alert, then the admin alert):
select money_refund_result('SDTEST-0099', true);
select title || '|' || body from notifications where order_id = :oid and kind = 'refund';
select money_refund_result('SDTEST-0002', false, 'Insufficient balance');
select title from notifications where user_id = 'c9000000-0000-4000-8000-000000000009' and title like 'Refund failed%';
\echo M7d money for an order cancelled for not being paid: it comes back on and is paid when the stock is still there; otherwise it all goes back (expect 8, cancelled, refund 0, paid|true|2, then a refund of 50000 and still cancelled):
reset role; select stock from products where id = :'bag';
set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select place_order('moneybags', '{"name":"Ada Obi","phone":"08035556666","mode":"pickup"}', jsonb_build_array(jsonb_build_object('product_id', :'bag', 'qty', 2)))->>'token' as tok2 \gset
select place_order('moneybags', '{"name":"Ada Obi","phone":"08035556666","mode":"pickup"}', jsonb_build_array(jsonb_build_object('product_id', :'bag', 'qty', 5)))->>'token' as tok3 \gset
reset role; select id as o2 from orders where public_token = :'tok2' \gset
select id as o3 from orders where public_token = :'tok3' \gset
insert into online_payments (reference, order_id, shop_id, amount, provider) select 'SDLATE-0002', id, shop_id, items_total, 'flutterwave' from orders where id = :o2;
insert into online_payments (reference, order_id, shop_id, amount, provider) select 'SDLATE-0003', id, shop_id, items_total, 'flutterwave' from orders where id = :o3;
update orders set created_at = now() - interval '3 days' where id in (:o2, :o3);
select tidy() >= 0 \g /dev/null
select status from orders where id = :o2;
update products set stock = stock - 4 where id = :'bag';
select r->>'refund' from money_paid('SDLATE-0002', 2000000) r;
select status || '|' || (cancel_reason is null) || '|' || (select stock from products where id = :'bag') from orders where id = :o2;
select r->>'refund' from money_paid('SDLATE-0003', 5000000) r;
select status from orders where id = :o3;
update products set stock = 8 where id = :'bag';
update receipt_emails set sent_at = now() where order_id in (:o2, :o3);
\echo M8 booking needs every item packed; then the order goes out with the courier:
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select money_book_info(:oid);
reset role; update order_items set packed = true where order_id = :oid;
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select (money_book_info(:oid))->'quote'->>'courier_id';
select money_save_shipment(:oid, '{"sb_order":"SB-TEST1","courier":"Dellyman","courier_phone":"08000000000","status":"pending","tracking_url":"https://example.com/t/1","cost":1800,"eta":"2030-01-02T12:00:00Z"}');
reset role; select o.status, o.rider_name, sh.price, sh.cost from orders o join shipments sh on sh.order_id = o.id where o.id = :oid;
\echo M9 booking twice is refused:
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select money_book_info(:oid);
\echo M10 the courier picks it up, then delivers it; the order is delivered and the customer is asked to confirm:
reset role;
select money_ship_update('SB-TEST1', '{"status":"picked_up","steps":[{"status":"Picked up","at":"2030-01-01T10:00:00Z"}]}')->>'status';
select money_ship_update('SB-TEST1', '{"status":"completed"}')->>'status';
select o.status, o.received_by, sh.status from orders o join shipments sh on sh.order_id = o.id where o.id = :oid;
select money_ship_update('SB-NOPE', '{"status":"completed"}')->>'found';
\echo M11 the order page shows the delivery:
set role anon; select m->'shipment'->>'courier', m->'shipment'->>'status', m->'shipment'->>'tracking_url', m->>'online' from order_money(:'tok') m;
\echo M12 a ShopDesk Delivery order is paid online only: no typed fee, no Money in, no own rider, no I have sent the money (expect five errors):
reset role; set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select place_order('moneybags', '{"name":"Ada Obi","phone":"08035556666","mode":"delivery","address":"12 Adeola Odeku Street, Victoria Island","area":"Victoria Island"}',
  jsonb_build_array(jsonb_build_object('product_id', :'bag', 'qty', 1)))->>'token' as tok2 \gset
reset role; select id as oid2 from orders where public_token = :'tok2' \gset
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select money_save_quotes(:oid2, '[{"courier_id":"gig","service_code":"gig-std","name":"GIG","cost":3000,"price":3400,"eta":null,"token":"tok2"}]');
set role authenticated; select set_delivery_fee(:oid2, 1500);
reset role; select money_pick_quote(:oid2, 'gig', 'gig-std')->>'price';
set role authenticated; select set_delivery_fee(:oid2, 1500);
select confirm_payment(:oid2);
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002'; select customer_says_paid(:'tok2');
reset role; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select money_start_payment(:'tok2', 'SDTEST-0004')->>'fee';
select money_paid('SDTEST-0004', 1379700)->>'credited';
reset role; update order_items set packed = true where order_id = :oid2;
set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select hand_to_rider(:oid2, 'Musa', '08031234567', now() + interval '1 day');
reset role; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select money_save_shipment(:oid2, '{"sb_order":"SB-TEST2","courier":"GIG","status":"pending","cost":3000}');
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000009';
select admin_money()->'online'->>'delivery', admin_money() ? 'owed';
\echo M13 a cancelled courier puts the order back to paid so the shop can book again:
select money_ship_update('SB-TEST2', '{"status":"cancelled"}')->>'status';
select o.status, (select count(*) from shipments where order_id = :oid2) from orders o where o.id = :oid2;
\echo M15 a shop that covers delivery picks a courier first; the customer pays only the items online, and the courier price comes out of the shop share and shows in its money out:
reset role; set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
update shops set delivery_paid_by = 'vendor';
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select place_order('moneybags', '{"name":"Ada Obi","phone":"08035556666","mode":"delivery","address":"12 Adeola Odeku Street, Victoria Island","area":"Victoria Island"}',
  jsonb_build_array(jsonb_build_object('product_id', :'bag', 'qty', 1)))->>'token' as tok3 \gset
reset role; select id as oid3 from orders where public_token = :'tok3' \gset
set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select confirm_order(:oid3);
reset role; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000001';
select money_save_quotes(:oid3, '[{"courier_id":"gig","service_code":"gig-std","name":"GIG","cost":3000,"price":3400,"eta":null,"token":"tok3"},{"courier_id":"van","service_code":"van","name":"Big van","cost":11000,"price":12000,"eta":null,"token":"tok3"}]');
select money_pick_quote(:oid3, 'van', 'van');
select money_pick_quote(:oid3, 'gig', 'gig-std')->>'price';
select delivery_fee is null, delivery_by, confirmed_at is not null from orders where id = :oid3;
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select r->>'amount', r->>'delivery_part', r->>'fee' from money_start_payment(:'tok3', 'SDTEST-0003') r;
select money_paid('SDTEST-0003', 1032200)->>'credited';
select amount, kind, note like 'ShopDesk Delivery for %' from money_out where shop_id = (select id from shops where slug = 'moneybags');
\echo M16 ShopDesk Delivery is paid online, so Pay online cannot be switched off while it is on (expect an error):
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000009';
select admin_save_settings('{"online_pay_on": false}');
\echo M14 nobody calls the payment steps from the app directly (expect permission denied):
set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select money_paid('SDTEST-0002', 2279000);
select * from online_payments;
reset role;
select admin_save_settings('{"online_pay_on": false, "delivery_on": false}') from (select set_config('request.jwt.claim.sub', 'c9000000-0000-4000-8000-000000000009', false)) x;
reset role; select id as mshop from shops where slug = 'moneybags' \gset
\echo M17 with Pay online off, a shop is not paid online and is in Shops near you (expect false, t); only Admin marks a test shop (expect Not allowed):
set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select place_order('moneybags', '{"name":"Ada Obi","phone":"08035556666","mode":"pickup"}',
  jsonb_build_array(jsonb_build_object('product_id', :'bag', 'qty', 1)))->>'token' as tok4 \gset
select order_money(:'tok4')->>'online';
select exists (select 1 from jsonb_array_elements(shops_near()) x where x->>'slug' = 'moneybags');
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000003';
select admin_set_pay_test(:'mshop', true);
\echo M18 a test shop can be paid online while it is off for everyone, and leaves Shops near you (expect true, true, 10000 and true, f, t):
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000009';
select admin_set_pay_test(:'mshop', true);
select admin_shop_detail(:'mshop')->'shop'->>'pay_test';
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select order_money(:'tok4')->>'online';
reset role; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select r->>'amount', r->'shop'->>'test' from money_start_payment(:'tok4', 'SDTEST-0018') r;
set role authenticated;
select exists (select 1 from jsonb_array_elements(shops_near()) x where x->>'slug' = 'moneybags');
reset role;
select count(*) > 0 from audit_log where action = 'pay_test' and shop_id = :'mshop';
select admin_set_pay_test(:'mshop', false) from (select set_config('request.jwt.claim.sub', 'c9000000-0000-4000-8000-000000000009', false)) x;
\echo M19 ways to pay online: Paystack alone at first; Admin adds Monnify; a made-up one and a non-admin are refused; a test shop gets all three (expect paystack; monnify and paystack; a check error; Not allowed; the same two; permission denied for the payout accounts; all three):
set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select order_money(:'tok4')->>'gateways';
reset role; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000009';
select admin_save_settings('{"pay_gateways": ["monnify", "paystack"]}');
select admin_money()->'settings'->>'pay_gateways';
select admin_save_settings('{"pay_gateways": ["bitcoin"]}');
set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000003';
select admin_save_settings('{"pay_gateways": ["flutterwave"]}');
set role authenticated; set request.jwt.claim.sub = 'c9000000-0000-4000-8000-000000000002';
select order_money(:'tok4')->>'gateways';
select * from shop_payouts;
reset role;
select admin_set_pay_test(:'mshop', true) from (select set_config('request.jwt.claim.sub', 'c9000000-0000-4000-8000-000000000009', false)) x;
set role anon; select order_money(:'tok4')->>'gateways';
reset role;
select admin_set_pay_test(:'mshop', false), admin_save_settings('{"pay_gateways": ["paystack"]}') from (select set_config('request.jwt.claim.sub', 'c9000000-0000-4000-8000-000000000009', false)) x;
