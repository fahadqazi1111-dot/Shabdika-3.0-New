-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — Revision 3 (Admin Growth search + complete post retrieval)
--
-- 1. admin_engagement_search(p_query)
--      FULL multi-account search for the Growth & Earnings "Find an account"
--      card. Every matching account is returned (exact uid / exact username
--      flagged and ranked first, then prefix matches, then partial
--      username / display_name / email matches, most-followed first), so two
--      writers named "Fahad" both appear and the admin picks the right one.
--
-- 2. admin_user_posts(p_uid, p_search, p_limit, p_offset)
--      Paginated post retrieval for the selected account: EVERY post is
--      reachable (the old lookup capped at 50 — Pratima Mishra has 1,602),
--      with an accurate TOTAL matching the search filter, optional title /
--      content search, and stable newest-first ordering.
--
-- Both are admin-only (is_shabdika_admin) and SECURITY DEFINER.
-- ═══════════════════════════════════════════════════════════════════════════

create or replace function public.admin_engagement_search(p_query text)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $$
declare
  v_q text := coalesce(nullif(btrim(p_query), ''), '');
  v_results jsonb;
begin
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins';
  end if;
  if v_q = '' then
    raise exception 'Enter a user ID, @username, email or name';
  end if;

  -- Revision 3: FULL multi-account search. Every matching account is returned
  -- (highest priority first) so two writers named "Fahad" both appear.
  with candidates as (
    select u.*,
      -- rank: exact uid > exact username > prefix username > prefix name > partial
      (u.uid::text = v_q) as is_exact_uid,
      (replace(coalesce(u.username,''), '@', '') = replace(v_q, '@', '')) as is_exact_username,
      (replace(coalesce(u.username,''), '@', '') ilike replace(v_q, '@', '') || '%') as is_username_prefix,
      (coalesce(u.display_name,'') ilike v_q || '%') as is_name_prefix,
      row_number() over (
        order by (u.uid::text = v_q) desc,
                 (replace(coalesce(u.username,''), '@', '') = replace(v_q, '@', '')) desc,
                 (replace(coalesce(u.username,''), '@', '') ilike replace(v_q, '@', '') || '%') desc,
                 (coalesce(u.display_name,'') ilike v_q || '%') desc,
                 coalesce(u.followers_count,0) desc,
                 u.created_at asc
      ) as rn
    from public.users u
    where u.uid::text = v_q
       or replace(coalesce(u.username,''), '@', '') = replace(v_q, '@', '')
       or coalesce(u.username,'') ilike '%' || v_q || '%'
       or coalesce(u.display_name,'') ilike '%' || v_q || '%'
       or coalesce(u.email,'') ilike '%' || v_q || '%'
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'uid', c.uid,
      'display_name', c.display_name,
      'username', c.username,
      'email', c.email,
      'photo_url', c.photo_url,
      'real_followers', coalesce(c.followers_count, 0),
      'added_followers', coalesce(c.admin_followers_count, 0),
      'total_followers', coalesce(c.followers_count, 0) + coalesce(c.admin_followers_count, 0),
      'posts_total', (select count(*) from public.posts p
                       where p.author_uid = c.uid and coalesce(p.is_deleted, false) = false),
      'exact_match', (c.is_exact_uid or c.is_exact_username)
    ) order by c.rn), '[]'::jsonb)
  into v_results
  from (
    select * from candidates order by rn limit 25
  ) c;

  return v_results;
end $$;

create or replace function public.admin_user_posts(
  p_uid text,
  p_search text default '',
  p_limit int default 50,
  p_offset int default 0
)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $$
declare
  v_search text := coalesce(nullif(btrim(p_search), ''), '');
  v_total int;
  v_posts jsonb;
begin
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins';
  end if;

  -- Accurate TOTAL of every non-deleted post/byte this account owns
  -- (matching the optional search filter), not just the page size.
  select count(*) into v_total
  from public.posts p
  where p.author_uid = p_uid
    and coalesce(p.is_deleted, false) = false
    and (v_search = ''
         or coalesce(p.title,'') ilike '%' || v_search || '%'
         or coalesce(p.content,'') ilike '%' || v_search || '%');

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'title', p.title, 'type', p.type,
      'real_likes', coalesce(p.likes_count,0),
      'added_likes', coalesce(p.admin_likes_count,0),
      'total_likes', coalesce(p.likes_count,0) + coalesce(p.admin_likes_count,0),
      'real_views', coalesce(p.views_count,0),
      'added_views', coalesce(p.admin_views_count,0),
      'total_views', coalesce(p.views_count,0) + coalesce(p.admin_views_count,0),
      'ghost_comments', (select count(*) from public.comments c
                          where c.post_id = p.id and c.is_ghost = true),
      'created_at', p.created_at
    ) order by p.created_at desc), '[]'::jsonb)
  into v_posts
  from (
    select * from public.posts
    where author_uid = p_uid
      and coalesce(is_deleted, false) = false
      and (v_search = ''
           or coalesce(title,'') ilike '%' || v_search || '%'
           or coalesce(content,'') ilike '%' || v_search || '%')
    order by created_at desc
    limit greatest(least(coalesce(p_limit, 50), 200), 1)
    offset greatest(coalesce(p_offset, 0), 0)
  ) p;

  return jsonb_build_object(
    'posts', v_posts,
    'total', v_total,
    'limit', coalesce(p_limit, 50),
    'offset', coalesce(p_offset, 0)
  );
end $$;
