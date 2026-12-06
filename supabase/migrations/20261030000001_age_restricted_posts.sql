-- ═══════════════════════════════════════════════════════════════════════════
-- Task 54 — Age-restricted posts + review workflow (+ reel thumbnails use
-- the existing cover_image_url column, no storage schema change needed).
--
-- Model:
--   posts.age_restricted  = author marked the post 18+
--   posts.review_status   = NULL (no review needed) | 'pending' | 'approved' | 'rejected'
--   • age_restricted + published → review_status starts 'pending'
--   • pending/rejected posts are hidden from all public surfaces (client-side
--     filters) and only listed for the author + in the admin review queue
--   • approved → appears in feeds, always blurred with an "Age restricted"
--     overlay until the viewer passes one-time age verification
--   • users.age_verified_at = one-time 18+ verification timestamp per user
-- ═══════════════════════════════════════════════════════════════════════════

alter table public.posts add column if not exists age_restricted boolean not null default false;
alter table public.posts add column if not exists review_status text;
alter table public.posts add column if not exists review_requested_at timestamptz;
alter table public.posts add column if not exists reviewed_at timestamptz;
alter table public.users add column if not exists age_verified_at timestamptz;

create index if not exists idx_posts_review_pending
  on public.posts (created_at desc)
  where review_status = 'pending';

-- ── One-time age verification (must be 18+). Idempotent — re-verifying is
--    harmless and keeps the timestamp fresh.
create or replace function public.verify_my_age(p_dob date)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text;
  v_age int;
begin
  v_uid := auth.uid()::text;
  if v_uid is null or v_uid = '' then
    raise exception 'NOT_SIGNED_IN';
  end if;
  if p_dob is null then
    return false;
  end if;
  v_age := date_part('year', age(p_dob))::int;
  if v_age < 18 then
    return false;
  end if;
  update public.users set age_verified_at = now() where uid = v_uid;
  return true;
end;
$$;

-- ── Admin approve/reject with automatic author notification.
--    Follows the existing SECURITY DEFINER admin RPC convention
--    (dashboard access is already gated by super-admin PIN / staff login).
create or replace function public.admin_review_post(p_post_id text, p_action text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_admin       text;
  v_admin_name  text;
  v_admin_image text;
  v_author      text;
  v_title       text;
  v_content     text;
begin
  v_admin := auth.uid()::text;
  if v_admin is null or v_admin = '' then
    raise exception 'NOT_SIGNED_IN';
  end if;
  if coalesce(p_action, '') not in ('approve', 'reject') then
    raise exception 'BAD_ACTION';
  end if;

  select display_name, photo_url
    into v_admin_name, v_admin_image
    from public.users where uid = v_admin;
  v_admin_name := coalesce(v_admin_name, 'Shabdika Team');

  select author_uid,
         coalesce(nullif(trim(caption), ''), nullif(trim(content), ''), 'your post')
    into v_author, v_title
    from public.posts where id::text = p_post_id;
  if v_author is null then
    raise exception 'POST_NOT_FOUND';
  end if;

  if p_action = 'approve' then
    update public.posts
      set review_status = 'approved', reviewed_at = now()
      where id::text = p_post_id;
    v_content := 'Your post "' || coalesce(v_title, '') || '" passed review and is now live 🎉';
  else
    update public.posts
      set review_status = 'rejected', reviewed_at = now()
      where id::text = p_post_id;
    v_content := 'Your post "' || coalesce(v_title, '') || '" was rejected after review by our team.';
  end if;

  insert into public.notifications (
    recipient_uid, sender_uid, sender_name, sender_image,
    type, target_id, content, is_read, count, created_at
  ) values (
    v_author, v_admin, v_admin_name, v_admin_image,
    'post_review', p_post_id, v_content, false, 1, now()
  );
end;
$$;

-- Self-check
do $$
begin
  if not exists (select 1 from information_schema.columns
                 where table_name = 'posts' and column_name = 'review_status') then
    raise exception 'posts.review_status missing';
  end if;
  if not exists (select 1 from information_schema.columns
                 where table_name = 'users' and column_name = 'age_verified_at') then
    raise exception 'users.age_verified_at missing';
  end if;
  if not exists (select 1 from pg_proc where proname = 'admin_review_post') then
    raise exception 'admin_review_post missing';
  end if;
  raise notice 'Task 54 migration OK';
end $$;
