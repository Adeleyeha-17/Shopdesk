\set ON_ERROR_STOP off
\set QUIET on
\pset tuples_only on
\pset format unaligned
-- Shop verification: ID photo and selfie, your decision, the tick on the shop page, a new bank account takes it away.
reset role;
insert into auth.users values ('7e510000-0000-4000-8000-000000000001', 'bisi@example.com'), ('7e510000-0000-4000-8000-000000000002', 'chi@example.com'),
  ('7e510000-0000-4000-8000-000000000009', 'boss@example.com') on conflict do nothing;
insert into admins (user_id) values ('7e510000-0000-4000-8000-000000000009') on conflict do nothing;
insert into shops (owner_id, name, slug, status, reviewed_at, bank, account_number, account_name) values
  ('7e510000-0000-4000-8000-000000000001', 'Bisi Wears', 'bisiwears', 'active', now(), 'OPay', '0123456784', 'BISI ADE'),
  ('7e510000-0000-4000-8000-000000000002', 'Chi Gadgets', 'chigadgets', 'pending', null, 'OPay', '0123456785', 'CHI OKO');
update shops set verify_status = 'none', verified_at = null where slug = 'bisiwears';
select id || '/' as bisi from shops where slug = 'bisiwears' \gset
select id || '/' as chi from shops where slug = 'chigadgets' \gset
select id as bid from shops where slug = 'bisiwears' \gset

\echo V1 the shop page says not verified (expect false):
select get_storefront('bisiwears')->'shop'->>'verified';

\echo V2 a shop adds photos only to its own folder (expect t, f):
set role authenticated; set request.jwt.claim.sub = '7e510000-0000-4000-8000-000000000001';
select verify_photo_access(:'bisi' || 'id.jpg', true);
select verify_photo_access(:'chi' || 'id.jpg', true);

\echo V3 photos from another shop or the same photo twice are refused (expect 2 errors):
select submit_verification(:'chi' || 'id.jpg', :'bisi' || 'me.jpg', 'BISI ADE');
select submit_verification(:'bisi' || 'id.jpg', :'bisi' || 'id.jpg', 'BISI ADE');
\echo V3b strict: the name typed from the ID must be the bank account names; a missing or extra name or a different spelling is refused, the order can differ (expect 3 errors, then t):
select submit_verification(:'bisi' || 'id.jpg', null, 'BISI');
select submit_verification(:'bisi' || 'id.jpg', null, 'Bisi Grace Ade');
select submit_verification(:'bisi' || 'id.jpg', null, 'Bisy Ade');
select same_names('ADE, Bisi', 'BISI ADE');

\echo V4 sent: waiting, you hear about it, it cannot be sent twice, no more photos can be added (expect pending, the alert, an error, f):
select submit_verification(:'bisi' || 'id.jpg', null, 'Ade Bisi');
reset role; select verify_status from shops where slug = 'bisiwears';
select kind || '|' || title || '|' || body || '|' || url from notifications where user_id = '7e510000-0000-4000-8000-000000000009' and kind = 'verify';
set role authenticated;
select submit_verification(:'bisi' || 'id.jpg', null, 'Ade Bisi');
select verify_photo_access(:'bisi' || 'id2.jpg', true);

\echo V5 shops cannot see the list, decide or read the photos; you can (expect an error, an error, f, then 1 and t):
select admin_verifications();
select admin_verify_shop(:'bid', true);
select verify_photo_access(:'bisi' || 'id.jpg', false);
set request.jwt.claim.sub = '7e510000-0000-4000-8000-000000000009';
select jsonb_array_length(admin_verifications());
select verify_photo_access(:'bisi' || 'id.jpg', false);

\echo V6 rejecting needs a reason; with one, the photos come back to delete and the shop hears why (expect an error, 2, rejected, the message):
select admin_verify_shop(:'bid', false, 'no');
select jsonb_array_length(admin_verify_shop(:'bid', false, 'The selfie is too dark')->'photos');
reset role; select verify_status || '|' || verify_note || '|' || (id_photo is null) from shops where slug = 'bisiwears';
select body from shop_messages where shop_id = :'bid' order by id desc limit 1;

\echo V7 sent again and approved: the tick shows, no photos kept, not twice (expect true, t, an error):
set role authenticated; set request.jwt.claim.sub = '7e510000-0000-4000-8000-000000000001';
select submit_verification(:'bisi' || 'id3.jpg', :'bisi' || 'me3.jpg', 'Bisi Ade');
set request.jwt.claim.sub = '7e510000-0000-4000-8000-000000000009';
select admin_verify_shop(:'bid', true) \g /dev/null
select get_storefront('bisiwears')->'shop'->>'verified';
reset role; select id_photo is null and selfie_photo is null and verified_at is not null from shops where slug = 'bisiwears';
set role authenticated;
select admin_verify_shop(:'bid', true);

\echo V8 a shop cannot mark itself verified (expect an error):
set request.jwt.claim.sub = '7e510000-0000-4000-8000-000000000002';
update shops set verify_status = 'verified' where slug = 'chigadgets';

\echo V9 a new bank account takes the tick away; other changes do not (expect verified, none):
set request.jwt.claim.sub = '7e510000-0000-4000-8000-000000000001';
update shops set whatsapp = '08031234567' where slug = 'bisiwears';
reset role; select verify_status from shops where slug = 'bisiwears';
set role authenticated;
update shops set account_number = '0123456786' where slug = 'bisiwears';
reset role; select verify_status from shops where slug = 'bisiwears';
