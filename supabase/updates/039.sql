-- 039: the card or transfer fee a customer pays online covers what the gateway really takes.

create or replace function public.online_fee(p_base int) returns int
language plpgsql immutable set search_path = public as $$
declare b numeric := coalesce(p_base, 0); f int := 0; ps int; fw int;
begin
  if b <= 0 then return 0; end if;
  for i in 1..3 loop
    ps := case when b + f < 2500 and ceil(b * 1000 / 985) < 2500 then ceil(b * 1000 / 985)::int - p_base
      else least(ceil((b + 100) * 1000 / 985)::int - p_base, 2000) end;
    fw := case when b + f < 10000 and ceil(b * 10000 / 9785) < 10000 then ceil(b * 10000 / 9785)::int - p_base
      when ceil((b + 50) * 10000 / 9785) <= 100000 then ceil((b + 50) * 10000 / 9785)::int - p_base
      else 2200 end;
    f := greatest(ps, fw);
  end loop;
  return f;
end $$;
