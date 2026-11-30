-- 038: payments that go wrong. A short payment (less than was due) no longer disappears: the order stays unpaid, you get an
-- alert and a Log line to refund it. A payment that lands after the order was cancelled, or a second payment for the same
-- order, alerts you and tells the customer the money is coming back. Run after 037. Safe to run more than once.

alter table public.online_payments drop constraint if exists online_payments_status_check;
alter table public.online_payments add constraint online_payments_status_check check (status in ('started', 'paid', 'short'));

create or replace function public.money_paid(p_ref text, p_kobo bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.online_payments; v public.orders; v_due int; v_amt int; v_code text; v_by text; v_extra int;
begin
  select * into p from public.online_payments where reference = p_ref for update;
  if not found then raise exception 'Unknown payment.'; end if;
  if p.status = 'paid' then return jsonb_build_object('order_id', p.order_id, 'already', true); end if;
  select * into v from public.orders where id = p.order_id for update;
  v_code := public.order_code((select order_prefix from public.shops where id = v.shop_id), v.id);
  v_by := initcap(p.provider);
  -- less than asked (a short bank transfer): the order stays unpaid and you hear about it once, to refund it
  if coalesce(p_kobo, 0) < (p.amount + p.fee + p.service)::bigint * 100 then
    if p.status <> 'short' then
      update public.online_payments set status = 'short' where reference = p.reference;
      insert into public.audit_log (actor, action, shop_id, detail) values (null, 'online_short', p.shop_id,
        left(v_code || ': ' || public.naira((p_kobo / 100)::int) || ' came in through ' || v_by || ' but ' || public.naira(p.amount + p.fee + p.service)
          || ' was due. The order stays unpaid. Refund it in ' || v_by || ' (ref ' || p.reference || ').', 300));
      perform public.notify_admins('money', 'Short payment to refund', v_code || ' · ' || v_by, '/admin#log');
    end if;
    return jsonb_build_object('order_id', p.order_id, 'short', true);
  end if;
  v_due := v.items_total + case when v.delivery_paid_by = 'customer' then coalesce(v.delivery_fee, 0) else 0 end - v.amount_paid;
  v_amt := least(p.amount, greatest(v_due, 0));
  update public.online_payments set status = 'paid', paid_at = now() where reference = p.reference;
  if v_amt > 0 and v.status in ('awaiting', 'part') then
    insert into public.payments (order_id, shop_id, amount, method) values (v.id, v.shop_id, v_amt, 'online');
    update public.orders set amount_paid = amount_paid + v_amt, customer_says_paid = false, confirmed_at = coalesce(confirmed_at, now()),
      status = case when v_amt >= v_due then 'paid' else 'part' end, paid_at = case when v_amt >= v_due then now() else paid_at end
    where id = v.id;
  else
    v_amt := 0;
  end if;
  -- the shop covers delivery: what it paid ShopDesk for the courier shows in its money out
  if v_amt > 0 and p.delivery_part > 0 and v.delivery_paid_by <> 'customer' then
    insert into public.money_out (shop_id, amount, kind, note) values (v.shop_id, p.delivery_part, 'transport',
      left('ShopDesk Delivery for ' || v_code, 80));
  end if;
  -- paid twice, or after the order was cancelled: you refund the extra, and the customer is told it's coming back
  if v_amt < p.amount then
    v_extra := p.amount - v_amt;
    insert into public.audit_log (actor, action, shop_id, detail) values (null, 'online_overpaid', p.shop_id,
      left(v_code || ': paid ' || public.naira(p.amount) || ' through ' || v_by || ', ' || public.naira(v_extra) || ' more than was due'
        || case when v.status = 'cancelled' then ' (the order was cancelled)' else '' end || '. Refund it in ' || v_by || ' (ref ' || p.reference || ').', 300));
    perform public.notify_admins('money', 'Payment to refund', v_code || ' · ' || public.naira(v_extra) || ' · ' || v_by, '/admin#log');
    perform set_config('shopdesk.system', 'on', true);
    perform public.notify(v.customer_id, v.id, 'refund', 'Your money is coming back',
      public.naira(v_extra) || ' for ' || v_code || ' came in after '
        || case when v.status = 'cancelled' then 'the order was cancelled' else 'it was already paid' end || '. We''ll refund it to you.', '/o/' || v.public_token);
  end if;
  return jsonb_build_object('order_id', p.order_id, 'credited', v_amt);
end $$;
