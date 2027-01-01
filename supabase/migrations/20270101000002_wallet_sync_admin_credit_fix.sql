-- Shabdika 3.0 rev 27 (2027-01-01): wallet_sync_totals did not count batches with
-- source = 'admin_credit' — so every admin-compensation credit silently never
-- appeared in the user's balance. Added 'admin_credit' to the counted sources.
-- Already applied to production; committed here for the repo history.
create or replace function public.wallet_sync_totals(p_uid text)
returns void
language plpgsql
security definer
set search_path = public
as $$
DECLARE
  v_purchased int;
  v_received  int;
BEGIN
  SELECT coalesce(sum(coins_remaining), 0) INTO v_purchased
    FROM public.coin_batches
   WHERE uid = p_uid AND source IN ('purchase', 'admin', 'admin_credit');
  SELECT coalesce(sum(coins_remaining), 0) INTO v_received
    FROM public.coin_batches
   WHERE uid = p_uid AND source = 'gift_received';

  INSERT INTO public.wallets(uid) VALUES (p_uid) ON CONFLICT (uid) DO NOTHING;
  UPDATE public.wallets
     SET coins = v_purchased, received_coins = v_received, updated_at = now()
   WHERE uid = p_uid;
END $$;
