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
      'spend_breakdown', coalesce((
        select jsonb_agg(jsonb_build_object(
          'kind', b.kind, 'total', b.total, 'count', b.cnt, 'last_at', b.last_at
        ) order by b.total desc)
        from (
          select kind, sum(-delta) as total, count(*) as cnt, max(created_at) as last_at
          from public.coin_ledger
          where uid = p_uid and delta < 0 and not is_demo
          group by kind
        ) b
      ), '[]'::jsonb),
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
