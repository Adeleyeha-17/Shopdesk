-- 037: shop verification. A shop sends a photo of the owner's ID card and a selfie taken in the app; you compare both with
-- the bank account name and approve or reject. Verified shops get a tick on their shop page. The photos are private (only
-- the shop can add them, only you can see them) and are deleted once you decide. No ID number is ever asked for or kept.
-- Shops you have already approved count as verified. Changing the bank account takes the tick away until it is checked again.
-- Run after 036. Safe to run more than once.

alter table public.shops add column if not exists verify_status text not null default 'none';
alter table public.shops drop constraint if exists shops_verify_status_check;
alter table public.shops add constraint shops_verify_status_check check (verify_status in ('none', 'pending', 'verified', 'rejected'));
alter table public.shops add column if not exists verify_note text not null default '';
alter table public.shops add column if not exists verified_at timestamptz;
alter table public.shops add column if not exists verify_sent_at timestamptz;
alter table public.shops add column if not exists id_photo text;
alter table public.shops add column if not exists selfie_photo text;

-- shops you approved yourself before this check existed
update public.shops set verify_status = 'verified', verified_at = coalesce(reviewed_at, now())
where verify_status = 'none' and status in ('active', 'suspended') and reviewed_at is not null;

-- a new bank account means the tick has to be earned again
create or replace function public.shops_verify_reset() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.verify_status in ('verified', 'pending') and (new.account_number is distinct from old.account_number
      or new.account_name is distinct from old.account_name or new.bank is distinct from old.bank) then
    new.verify_status := 'none'; new.verified_at := null; new.verify_note := '';
  end if;
  return new;
end $$;
drop trigger if exists shops_verify_reset on public.shops;
create trigger shops_verify_reset before update of account_number, account_name, bank on public.shops
  for each row execute function public.shops_verify_reset();

-- who may add or see a verification photo: the shop (its own folder, add only) and you
create or replace function public.verify_photo_access(p_name text, p_upload boolean default false) returns boolean
language sql stable security definer set search_path = public as $$
  select case when p_upload then (storage.foldername(p_name))[1] = public.my_shop_id()::text
    and exists (select 1 from public.shops s where s.id = public.my_shop_id() and s.verify_status in ('none', 'rejected'))
  else public.is_admin() end;
$$;
revoke execute on function public.verify_photo_access(text, boolean) from public, anon;
grant execute on function public.verify_photo_access(text, boolean) to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('verify-photos', 'verify-photos', false, 5242880, array['image/jpeg'])
  on conflict (id) do nothing;
drop policy if exists verify_photos_insert on storage.objects;
create policy verify_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'verify-photos' and public.verify_photo_access(name, true));
drop policy if exists verify_photos_read on storage.objects;
create policy verify_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'verify-photos' and public.verify_photo_access(name, false));
drop policy if exists verify_photos_admin_delete on storage.objects;
create policy verify_photos_admin_delete on storage.objects for delete to authenticated
  using (bucket_id = 'verify-photos' and public.is_admin());

-- the shop sends its two photos
create or replace function public.submit_verification(p_id_photo text, p_selfie text) returns void
language plpgsql security definer set search_path = public as $$
declare v public.shops; v_dir text;
begin
  select * into v from public.shops where id = public.my_shop_id() for update;
  if not found then raise exception 'Set up your shop first.'; end if;
  if v.verify_status = 'verified' then raise exception 'Your shop is already verified.'; end if;
  if v.verify_status = 'pending' then raise exception 'We are already checking your shop.'; end if;
  if char_length(trim(coalesce(v.account_name, ''))) = 0 then raise exception 'Add your bank account first.'; end if;
  v_dir := v.id::text || '/';
  if coalesce(p_id_photo, '') not like v_dir || '%' or coalesce(p_selfie, '') not like v_dir || '%' or p_id_photo = p_selfie then
    raise exception 'Add a photo of your ID and a selfie.';
  end if;
  update public.shops set verify_status = 'pending', verify_note = '', verify_sent_at = now(), id_photo = p_id_photo, selfie_photo = p_selfie
  where id = v.id;
  perform public.notify_admins('verify', 'Shop to verify', v.name, '/admin#applications');
end $$;
revoke all on function public.submit_verification(text, text) from public, anon;
grant execute on function public.submit_verification(text, text) to authenticated;

-- your list of shops waiting to be verified
create or replace function public.admin_verifications() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'slug', s.slug, 'status', s.status, 'owner_email', u.email,
      'bank', s.bank, 'account_name', s.account_name, 'sent_at', s.verify_sent_at, 'id_photo', s.id_photo, 'selfie_photo', s.selfie_photo) order by s.verify_sent_at)
    from public.shops s left join auth.users u on u.id = s.owner_id where s.verify_status = 'pending'), '[]'::jsonb);
end $$;

-- you decide; the photos' paths come back so the app deletes them, and the shop hears it in its ShopDesk chat
create or replace function public.admin_verify_shop(p_shop uuid, p_ok boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.shops; v_note text := left(trim(coalesce(p_note, '')), 300);
begin
  if not public.is_admin() then raise exception 'Not allowed.'; end if;
  select * into v from public.shops where id = p_shop for update;
  if not found then raise exception 'Shop not found.'; end if;
  if v.verify_status <> 'pending' then raise exception 'This shop is not waiting to be verified.'; end if;
  if not p_ok and char_length(v_note) < 5 then raise exception 'Write why (the shop sees it).'; end if;
  update public.shops set verify_status = case when p_ok then 'verified' else 'rejected' end, verify_note = case when p_ok then '' else v_note end,
    verified_at = case when p_ok then now() end, id_photo = null, selfie_photo = null
  where id = v.id;
  insert into public.audit_log (actor, action, shop_id, detail) values (auth.uid(), case when p_ok then 'verify' else 'verify_reject' end, v.id, coalesce(nullif(v_note, ''), 'verified'));
  perform public.shopdesk_says(v.id, case when p_ok
    then v.name || ' is verified. Customers now see the tick on your shop page.'
    else 'We couldn''t verify ' || v.name || ': ' || v_note || E'\nTry again in the Shop tab.' end);
  return jsonb_build_object('photos', (select coalesce(jsonb_agg(x), '[]'::jsonb) from unnest(array[v.id_photo, v.selfie_photo]) x where x is not null));
end $$;
revoke all on function public.admin_verifications(), public.admin_verify_shop(uuid, boolean, text) from public, anon;
grant execute on function public.admin_verifications(), public.admin_verify_shop(uuid, boolean, text) to authenticated;

-- the shop page shows the tick
create or replace function public.get_storefront(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'shop', jsonb_build_object('name', s.name, 'slug', s.slug, 'bank', s.bank, 'account_number', s.account_number, 'account_name', s.account_name,
      'allow_part_payment', s.allow_part_payment, 'delivery_paid_by', s.delivery_paid_by, 'verified', s.verify_status = 'verified',
      'banner', case when s.banner <> '' and (s.banner_until is null or s.banner_until >= (now() at time zone 'Africa/Lagos')::date) then s.banner end,
      'has_coupons', exists (select 1 from public.coupons c where c.shop_id = s.id and c.active
        and (c.ends_on is null or c.ends_on >= (now() at time zone 'Africa/Lagos')::date))) || public.shop_rating(s.id),
    'products', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'price', p.price, 'sale_price', p.sale_price, 'stock', p.stock,
        'photo_path', p.photo_path, 'option_label', p.option_label, 'description', p.description,
        'options', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'price', o.price, 'sale_price', o.sale_price, 'stock', o.stock)
          order by o.sort_order, o.created_at) from public.product_options o where o.product_id = p.id), '[]'::jsonb)) order by p.created_at desc)
      from public.products p where p.shop_id = s.id and p.active and not p.hidden_by_admin), '[]'::jsonb))
  from public.shops s where s.slug = lower(p_slug) and public.shop_open(s) and not public.shop_owes(s.id);
$$;
