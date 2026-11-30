-- 039: the card or transfer fee a customer pays online covers what the gateway really takes.
--   Flutterwave takes 2% (at most ₦2,000), plus 7.5% VAT on that fee, plus ₦50 stamp duty on payments of ₦10,000 or more,
--   all from ShopDesk's part of a split payment. The fee was worked out from Paystack's price only, so on Flutterwave
--   ShopDesk's part could come up short. The fee is now whichever is higher, Paystack's or Flutterwave's, so the shop still
--   gets its full amount and ShopDesk's own fee stays whole, whichever gateway takes the payment.
--   In Flutterwave, set Settings > Business preference > Fee settings > Transaction fees to "Charge me for this": the fee is
--   already in the total here, so the customer sees one total everywhere.
-- Run after 038. Safe to run more than once.

-- The fee added on top so that what's left after the gateway's charges is p_base (naira). Rounded up.
--   Paystack: 1.5% + ₦100, the ₦100 waived under ₦2,500, at most ₦2,000.
--   Flutterwave: 2% of the total, at most ₦2,000, plus 7.5% VAT on it (2.15%, at most ₦2,150), plus ₦50 stamp duty from
--   ₦10,000, so at most ₦2,200.
-- The higher of the two is taken. When that fee takes the total past ₦2,500 or ₦10,000, the other gateway's charge for the
-- new total is used, so it is worked out again until it settles (at most three rounds).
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
