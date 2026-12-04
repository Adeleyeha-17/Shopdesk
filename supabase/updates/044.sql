-- 044: orders whose courier was Fez no longer show Fez. The shop books them with Shipbubble's cheapest courier; the price
-- the customer paid for delivery stays the same.
-- Run after 043. Safe to run more than once.
update public.orders set delivery_quote = (delivery_quote - 'token' - 'service_code') || '{"courier_id": null, "name": "ShopDesk Delivery"}'::jsonb
where delivery_quote->>'courier_id' = 'fez';
