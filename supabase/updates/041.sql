-- 041: a new shop sends a photo of the owner's ID before it goes to ShopDesk for approval (no selfie).
--   The form is step 1; the ID photo and the full name on it are step 2, and only then are you told "New shop waiting".
--   Strict: the name on the ID must be the bank account's names (spelt the same, none missing or extra), or it is refused
--   and they use a bank account in their ID name. A shop can't be approved until its ID is checked. New shops still
--   waiting without an ID are asked for it next time they open the app.
-- Run after 040. Safe to run more than once.

alter table public.shops add column if not exists id_name text;

drop trigger if exists shops_notify_admins on public.shops;

-- The same names, spelt the same, none missing or extra (the order can differ: IDs and banks list them differently).
create or replace function public.name_key(t text) returns text
language sql immutable set search_path = public as $$
  select coalesce(string_agg(w, ' ' order by w), '') from regexp_split_to_table(upper(regexp_replace(coalesce(t, ''), '[^A-Za-z]+', ' ', 'g')), ' ') w where w <> '';
$$;
create or replace function public.same_names(a text, b text) returns boolean
language sql immutable set search_path = public as $$
  select public.name_key(a) <> '' and public.name_key(a) = public.name_key(b);
$$;

drop function if exists public.submit_verification(text, text);
create or replace function public.submit_verification(p_id_photo text, p_selfie text, p_id_name text) returns void
language plpgsql security definer set search_path = public as $$
declare v public.shops; v_dir text;
begin
  select * into v from public.shops where id = public.my_shop_id() for update;
  if not found then raise exception 'Set up your shop first.'; end if;
  if v.verify_status = 'verified' then raise exception 'Your shop is already verified.'; end if;
  if v.verify_status = 'pending' then raise exception 'We are already checking your shop.'; end if;
  if char_length(trim(coalesce(v.account_name, ''))) = 0 then raise exception 'Add your bank account first.'; end if;
  if char_length(trim(coalesce(p_id_name, ''))) < 3 then raise exception 'Type your full name as it is on your ID.'; end if;
  -- strict: the names on the ID are the bank account's names
  if not public.same_names(p_id_name, v.account_name) then
    raise exception 'The name on your ID must be your bank account name, %. Use a bank account in the name on your ID.', v.account_name; end if;
  v_dir := v.id::text || '/';
  -- a photo of the ID is all that's asked for (p_selfie is no longer sent; kept so older apps still work)
  if coalesce(p_id_photo, '') not like v_dir || '%' or (p_selfie is not null and (p_selfie not like v_dir || '%' or p_id_photo = p_selfie)) then
    raise exception 'Add a photo of your ID.';
  end if;
  update public.shops set verify_status = 'pending', verify_note = '', verify_sent_at = now(), id_photo = p_id_photo, selfie_photo = p_selfie, id_name = left(trim(p_id_name), 120)
  where id = v.id;
  -- a new shop: this is when it goes to ShopDesk for approval
  if v.status = 'pending' then perform public.notify_admins('new_shop', 'New shop waiting', v.name, '/admin#applications');
  else perform public.notify_admins('verify', 'Shop to verify', v.name, '/admin#applications'); end if;
end $$;
revoke all on function public.submit_verification(text, text, text) from public, anon;
grant execute on function public.submit_verification(text, text, text) to authenticated;

create or replace function public.admin_verifications() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'status', s.status, 'owner_email', u.email,
      'bank', s.bank, 'account_name', s.account_name, 'sent_at', s.verify_sent_at, 'id_photo', s.id_photo, 'selfie_photo', s.selfie_photo, 'id_name', s.id_name) order by s.verify_sent_at)
    from public.shops s left join auth.users u on u.id = s.owner_id where s.verify_status = 'pending'), '[]'::jsonb);
end $$;

create or replace function public.admin_review_shop(p_shop uuid, p_approve boolean, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v public.shops; v_note text := left(trim(coalesce(p_note, '')), 300);
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into v from public.shops where id = p_shop for update;
  if not found then raise exception 'Shop not found.'; end if;
  if v.status not in ('pending', 'rejected') then raise exception 'This shop is not waiting for approval.'; end if;
  if not p_approve and char_length(v_note) < 5 then raise exception 'Write why the shop is not approved (the vendor sees it).'; end if;
  -- a shop opens only once the owner's ID is checked
  if p_approve and v.verify_status <> 'verified' then raise exception 'Check their ID first.'; end if;
  update public.shops set status = case when p_approve then 'active' else 'rejected' end, reviewed_at = now(), review_note = v_note,
    paid_until = case when p_approve then coalesce(paid_until, now() + make_interval(days => (select trial_days from public.settings where id = 1))) else paid_until end
  where id = p_shop;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), case when p_approve then 'approve' else 'reject' end, p_shop, coalesce(nullif(v_note, ''), case when p_approve then 'approved' else '' end));
  perform public.shopdesk_says(v.id, case when p_approve
    then 'Good news: ' || v.name || ' is approved and open for orders. Your link: https://shopdesk.com.ng/' || v.slug || E'\nShare it on your WhatsApp status, in your chats and in your Instagram bio.'
    else 'We can''t open ' || v.name || ' yet: ' || v_note || E'\nFix it in the Shop tab, then reply here and we''ll check again.' end);
end $$;

create or replace function public.admin_application_checks() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_object_agg(id, verify_status) from public.shops where status = 'pending'), '{}'::jsonb);
end $$;
revoke all on function public.admin_application_checks() from public, anon;
grant execute on function public.admin_application_checks() to authenticated;
