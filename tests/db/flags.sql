\set ON_ERROR_STOP off
\set QUIET on
\pset tuples_only on
\pset format unaligned
-- Flags, send-it-back returns, the shop rules, and customers blocked for false complaints.
reset role;
insert into auth.users values ('ffffffff-0000-4000-8000-000000000001', 'flagshop@example.com'), ('ffffffff-0000-4000-8000-0000000000c1', 'fc1@example.com'),
  ('ffffffff-0000-4000-8000-0000000000c2', 'fc2@example.com') on conflict do nothing;
insert into admins values ('33333333-3333-3333-3333-333333333333') on conflict do nothing;
set role authenticated; set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-000000000001';
insert into shops (owner_id, name, slug, bank, account_number, account_name, whatsapp, sells, location) values (auth.uid(), 'Bisi Bags', 'bisibags', 'OPay', '0123456711', 'BISI F', '08000000011', 'Bags', 'Surulere');
reset role; update shops set status = 'active', rules_v = 0 where slug = 'bisibags';
select id as fshop from shops where slug = 'bisibags' \gset

\echo F1 a shop that has not accepted the new rules can not add products; after accepting it can (expect error, then 2 t):
set role authenticated; set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-000000000001';
insert into products (shop_id, name, price, stock, photo_path) values (my_shop_id(), 'Tote bag', 10000, 50, 'x/tote.jpg');
select (my_shop_flags()->>'rules_ok')::boolean = false;
\o /dev/null
select accept_shop_rules();
insert into products (shop_id, name, price, stock, photo_path) values (my_shop_id(), 'Tote bag', 10000, 50, 'x/tote.jpg');
\o
select (my_shop_flags()->>'rules_ok')::boolean;
reset role;
select id as tote from products where name = 'Tote bag' and shop_id = :'fshop' \gset

-- six delivered orders paid to the shop's account: four for customer 1, two for customer 2
create temp table fo (n int, token uuid);
grant all on fo to public;
do $$
declare g int; t uuid;
begin
  for g in 1..6 loop
    perform set_config('request.jwt.claim.sub', case when g <= 4 then 'ffffffff-0000-4000-8000-0000000000c1' else 'ffffffff-0000-4000-8000-0000000000c2' end, true);
    t := (place_order('bisibags', '{"name":"Ada","phone":"08055556666","mode":"pickup"}',
      jsonb_build_array(jsonb_build_object('product_id', (select id from products where name = 'Tote bag' and shop_id = (select id from shops where slug = 'bisibags')), 'qty', 1)))->>'token')::uuid;
    insert into fo values (g, t);
    update orders set status = 'delivered', done_at = now(), amount_paid = items_total where public_token = t;
  end loop;
end $$;
select token as k1 from fo where n = 1 \gset
select token as k2 from fo where n = 2 \gset
select token as k3 from fo where n = 3 \gset
select token as k4 from fo where n = 4 \gset
select token as k5 from fo where n = 5 \gset
select token as k6 from fo where n = 6 \gset
select id as o1 from orders where public_token = :'k1' \gset
select id as o2 from orders where public_token = :'k2' \gset
select id as o3 from orders where public_token = :'k3' \gset
select id as o4 from orders where public_token = :'k4' \gset
select id as o5 from orders where public_token = :'k5' \gset
select id as o6 from orders where public_token = :'k6' \gset
insert into storage.objects (bucket_id, name) select 'order-photos', o.id || '/c-aaaaaaaa-2222-4333-8444-55555555555' || f.n || '.jpg' from fo f join orders o on o.public_token = f.token;

set role authenticated; set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-0000000000c1';
\o /dev/null
select report_problem(:'k1', 'damaged', 'The strap is torn at the side.', array[:o1 || '/c-aaaaaaaa-2222-4333-8444-555555555551.jpg']);
select report_problem(:'k2', 'not_arrived', 'It never came to me at all.', '{}');
\o

\echo F2 asking for it back: not for an item that didnt arrive; more than was paid refused; then the customer sees it (expect 2 errors, then return 10000):
set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-000000000001';
select answer_problem(:o2, 'return', '', 5000);
select answer_problem(:o1, 'return', 'Send it back with my rider.', 99000);
\o /dev/null
select answer_problem(:o1, 'return', 'Send it back with my rider.', 10000);
\o
set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-0000000000c1';
select (get_order_public(:'k1')->'problem'->>'reply') || ' ' || (get_order_public(:'k1')->'problem'->>'refund_amount');

\echo F3 another shop cant mark it back; the shop gets it back and owes the refund in 48 hours (expect error, then sorted 10000 t):
set request.jwt.claim.sub = 'cccccccc-0000-4000-8000-000000000001'; select return_got(:o1);
set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-000000000001';
\o /dev/null
select return_got(:o1);
\o
reset role;
select status || ' ' || owed_amount || ' ' || (owed_by > now() + interval '47 hours') from problems where order_id = :o1;

\echo F4 the customer keeps it instead: closed, nothing owed, no flag (expect sorted t 0):
set role authenticated; set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-0000000000c1';
\o /dev/null
select report_problem(:'k3', 'wrong_item', 'This is the wrong colour bag.', array[:o3 || '/c-aaaaaaaa-2222-4333-8444-555555555553.jpg']);
\o
set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-000000000001';
\o /dev/null
select answer_problem(:o3, 'return', '', 10000);
\o
set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-0000000000c1';
\o /dev/null
select problem_customer(:'k3', 'keep_item');
\o
reset role;
select p.status || ' ' || (p.owed_amount is null) || ' ' || (select count(*) from shop_flags where shop_id = :'fshop') from problems p where order_id = :o3;

\echo F5 the customer wont give it back: ShopDesk decides (expect with_shopdesk shop):
set role authenticated; set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-0000000000c2';
\o /dev/null
select report_problem(:'k5', 'damaged', 'The zip is broken already.', array[:o5 || '/c-aaaaaaaa-2222-4333-8444-555555555555.jpg']);
\o
set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-000000000001';
\o /dev/null
select answer_problem(:o5, 'return', '', 10000);
select return_stuck(:o5);
\o
reset role;
select status || ' ' || escalated_by from problems where order_id = :o5;

reset role; update problems set created_at = now() - interval '40 days' where order_id in (:o1, :o3);
\echo F6 a return not collected in 3 days: the customer is refunded anyway and the shop gets flag 1 (expect sorted 10000, 1, t):
set role authenticated; set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-0000000000c1';
\o /dev/null
select report_problem(:'k4', 'damaged', 'The handle came off on day one.', array[:o4 || '/c-aaaaaaaa-2222-4333-8444-555555555554.jpg']);
\o
set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-000000000001';
\o /dev/null
select answer_problem(:o4, 'return', '', 10000);
\o
reset role;
update problems set answered_at = now() - interval '4 days' where order_id = :o4;
\o /dev/null
select money_tidy();
\o
select status || ' ' || owed_amount from problems where order_id = :o4;
select count(*) from shop_flags where shop_id = :'fshop';
select exists (select 1 from shop_messages where shop_id = :'fshop' and body like 'Flag 1 of 3:%');

select id as p2 from problems where order_id = :o2 \gset
select id as p5 from problems where order_id = :o5 \gset
\echo F7 ShopDesk decides two complaints against the shop: flag 2 is the final warning, flag 3 closes the page (expect 2 t, then suspended 3 t):
set role authenticated; set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
\o /dev/null
select admin_decide_problem(:p2, 'customer', 'Never delivered.');
\o
reset role;
select count(*) from shop_flags where shop_id = :'fshop';
select exists (select 1 from shop_messages where shop_id = :'fshop' and body like 'Flag 2 of 3 (final warning):%');
set role authenticated; set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
\o /dev/null
select admin_decide_problem(:p5, 'customer', 'The shop must take it back.');
\o
reset role;
select status || ' ' || (select count(*) from shop_flags where shop_id = :'fshop') || ' ' || exists (select 1 from audit_log where shop_id = :'fshop' and detail = '3 flags in 90 days (automatic)') from shops where id = :'fshop';
\echo F8 the shop sees its flags; deciding the same problem twice doesnt flag twice (expect 3, 3):
set role authenticated; set request.jwt.claim.sub = 'ffffffff-0000-4000-8000-000000000001';
select jsonb_array_length(my_shop_flags()->'flags');
reset role;
select add_shop_flag(:'fshop', (select id from problems where order_id = :o5), 'again');
select count(*) from shop_flags where shop_id = :'fshop';
\echo F9 a customer with 3 complaints decided against them in 90 days is blocked (expect f, t):
update problems set decision = 'shop', decided_at = now(), status = 'decided', closed_at = now() where order_id in (:o1, :o3);
select is_blocked('ffffffff-0000-4000-8000-0000000000c1');
insert into problems (order_id, shop_id, customer_id, kind, details) values (:o6, :'fshop', 'ffffffff-0000-4000-8000-0000000000c1', 'other', 'Something else is wrong.');
select id as p6 from problems where order_id = :o6 \gset
set role authenticated; set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
\o /dev/null
select admin_decide_problem(:p6, 'shop', 'Nothing was wrong.');
\o
reset role;
select is_blocked('ffffffff-0000-4000-8000-0000000000c1');
