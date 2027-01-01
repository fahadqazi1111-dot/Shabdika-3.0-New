-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — Coin Store Management: admin tools upgrade (rev 27)
-- Applied: 2027-01-01
--
--   1) admin_list_store_purchases (2-arg overload) — adds phone (from auth)
--      and the pack amount (INR + USD) to every verified-purchase row.
--   2) admin_search_store_users — exact-first ranked user search (uid /
--      username / display name / email) with wallet + spend aggregates.
--   3) admin_user_store_detail — full per-user view: wallet, stats, ledger
--      history (credits + spends) and purchase history.
--
-- All three are admin-only (is_shabdika_admin), security definer, and NONE
-- of them credit coins — crediting stays in the verified-only functions.
-- ═══════════════════════════════════════════════════════════════════════════

-- ── 1) Verified purchases list: + phone + amount ───────────────────────────
create or replace function public.admin_list_store_purchases(
  p_limit integer default 100,
  p_statuses text[] default array['verified','paid_not_credited']::text[]
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', s.id, 'uid', s.uid, 'package_id', s.package_id, 'coins', s.coins,
      'platform', s.platform, 'product_id', s.product_id, 'status', s.status,
      'is_demo', s.is_demo,
      'token_preview', case when s.purchase_token is null then null
                        else left(s.purchase_token, 14) || '...' || right(s.purchase_token, 6) end,
      'order_id', s.order_id,
      'created_at', s.created_at,
      'verified_at', s.verified_at,
      'credited_at', s.credited_at,
      'approved_by', s.approved_by,
      'approved_by_name', ua.display_name,
      'credit_error', s.credit_error,
      'display_name', u.display_name, 'username', u.username, 'email', u.email,
      'phone', au.phone,
      'amount_inr', pk.inr_price, 'amount_usd', pk.price_usd
    ) order by s.created_at desc)
    from (select * from public.coin_purchases
            where status = any(p_statuses)
            order by created_at desc
            limit greatest(coalesce(p_limit,100),1)) s
    left join public.users u on u.uid = s.uid
    left join public.users ua on ua.uid = s.approved_by
    left join auth.users au on au.id::text = s.uid
    left join public.coin_packs pk on pk.id = s.product_id
  ), '[]'::jsonb);
end $$;

-- ── 2) User search — exact match first, then prefix, then contains ─────────
create or replace function public.admin_search_store_users(
  p_query text,
  p_limit integer default 25
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_q text := coalesce(btrim(coalesce(p_query, '')), '');
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if v_q = '' then raise exception 'Search query required'; end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'uid', u.uid,
      'display_name', u.display_name,
      'username', u.username,
      'email', u.email,
      'phone', au.phone,
      'coins', coalesce(w.coins, 0),
      'demo_coins', coalesce(w.demo_coins, 0),
      'lifetime_purchased', coalesce(w.lifetime_purchased, 0),
      'lifetime_earned', coalesce(w.lifetime_earned, 0),
      'spent_total', coalesce(sp.spent, 0),
      'credits_total', coalesce(cr.credited, 0),
      'purchases_count', coalesce(pc.cnt, 0),
      'last_credit_at', lc.last_credit,
      'last_purchase_at', pc.last_purchase,
      'is_gold', u.is_gold,
      'is_verified', u.is_verified,
      'created_at', u.created_at
    ) order by m.rank, u.created_at desc)
    from (
      select uid, case
        when uid = v_q then 0
        when lower(coalesce(username,'')) = lower(v_q)
          or lower(coalesce(display_name,'')) = lower(v_q)
          or lower(coalesce(email,'')) = lower(v_q) then 1
        when uid ilike v_q || '%' then 2
        when username ilike v_q || '%'
          or display_name ilike v_q || '%'
          or email ilike v_q || '%' then 3
        else 4
      end as rank
      from public.users
      where uid ilike '%' || v_q || '%'
         or username ilike '%' || v_q || '%'
         or display_name ilike '%' || v_q || '%'
         or email ilike '%' || v_q || '%'
      limit 300
    ) m
    join public.users u on u.uid = m.uid
    left join public.wallets w on w.uid = u.uid
    left join auth.users au on au.id::text = u.uid
    left join (
      select uid, sum(-delta) as spent
      from public.coin_ledger
      where delta < 0 and not is_demo
      group by uid
    ) sp on sp.uid = u.uid
    left join (
      select uid, sum(delta) as credited
      from public.coin_ledger
      where delta > 0 and not is_demo
      group by uid
    ) cr on cr.uid = u.uid
    left join (
      select uid, count(*) as cnt, max(created_at) as last_purchase
      from public.coin_purchases
      group by uid
    ) pc on pc.uid = u.uid
    left join (
      select uid, max(created_at) as last_credit
      from public.coin_ledger
      where delta > 0 and not is_demo
      group by uid
    ) lc on lc.uid = u.uid
  ), '[]'::jsonb);
end $$;

-- ── 3) Per-user full detail: wallet + stats + ledger + purchases ───────────
create or replace function public.admin_user_store_detail(p_uid text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;

  return (
    select jsonb_build_object(
      'user', jsonb_build_object(
        'uid', u.uid, 'display_name', u.display_name, 'username', u.username,
        'email', u.email, 'phone', au.phone, 'is_gold', u.is_gold,
        'is_verified', u.is_verified, 'country', u.country,
        'created_at', u.created_at
      ),
      'wallet', jsonb_build_object(
        'coins', coalesce(w.coins, 0),
        'demo_coins', coalesce(w.demo_coins, 0),
        'lifetime_purchased', coalesce(w.lifetime_purchased, 0),
        'lifetime_earned', coalesce(w.lifetime_earned, 0),
        'received_coins', coalesce(w.received_coins, 0),
        'updated_at', w.updated_at
      ),
      'stats', jsonb_build_object(
        'spent_total', (select coalesce(sum(-delta),0) from public.coin_ledger
                         where uid = p_uid and delta < 0 and not is_demo),
        'credits_total', (select coalesce(sum(delta),0) from public.coin_ledger
                           where uid = p_uid and delta > 0 and not is_demo),
        'purchases_count', (select count(*) from public.coin_purchases where uid = p_uid),
        'paid_purchases_count', (select count(*) from public.coin_purchases
                                  where uid = p_uid and verified_at is not null)
      ),
      'ledger', coalesce((
        select jsonb_agg(jsonb_build_object(
          'id', l.id, 'delta', l.delta, 'kind', l.kind, 'note', l.note,
          'created_at', l.created_at, 'is_demo', l.is_demo
        ) order by l.created_at desc)
        from (select * from public.coin_ledger where uid = p_uid
                order by created_at desc limit 60) l
      ), '[]'::jsonb),
      'purchases', coalesce((
        select jsonb_agg(jsonb_build_object(
          'id', p.id, 'product_id', p.product_id, 'coins', p.coins,
          'status', p.status, 'order_id', p.order_id,
          'verified_at', p.verified_at, 'credited_at', p.credited_at,
          'approved_by', p.approved_by, 'credit_error', p.credit_error,
          'created_at', p.created_at
        ) order by p.created_at desc)
        from (select * from public.coin_purchases where uid = p_uid
                order by created_at desc limit 30) p
      ), '[]'::jsonb)
    )
    from public.users u
    left join public.wallets w on w.uid = u.uid
    left join auth.users au on au.id::text = u.uid
    where u.uid = p_uid
  );
end $$;
