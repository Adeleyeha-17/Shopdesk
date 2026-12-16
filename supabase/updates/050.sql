-- 050: one ShopDesk order number for every order, SD-00036. Run after 049.
create or replace function public.order_code(p_prefix text, p_id bigint) returns text
language sql immutable set search_path = public as $$
  select 'SD-' || lpad(p_id::text, 5, '0');
$$;
