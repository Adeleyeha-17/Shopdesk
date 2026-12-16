-- 030: reserve "carts", "legal", "terms" and "prohibited" as shop link names. They are now ShopDesk pages:
alter table public.shops drop constraint if exists shops_slug_reserved;
alter table public.shops add constraint shops_slug_reserved check (slug not in ('admin', 'privacy', 'orders', 'order', 'login', 'signin', 'shopdesk', 'help', 'support', 'api', 'app', 'email-off', 'account', 'shops', 'carts', 'legal', 'terms', 'prohibited'));
