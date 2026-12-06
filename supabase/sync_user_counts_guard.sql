-- Post-count guard + sync RPC
-- Root cause of "post count stuck at 1,000" (Rida): old app builds counted
-- fetched rows client-side; PostgREST caps responses at 1000 rows, and their
-- buggy syncUserCounts wrote that capped value back into users.public_posts_count.
--
-- Fix (DB-side, works for EVERY client version):
--   1. users_guard_post_counts trigger — whenever ANY update tries to change
--      public_posts_count / posts_count, the exact values are recomputed from
--      the posts table inside the same statement. Old builds writing a capped
--      1000 are silently corrected; normal profile edits are untouched.
--   2. sync_user_counts(p_uid text) RPC — one server-side authoritative recount
--      + write. The Flutter app calls this instead of client-side counting.
--
-- Semantics match the app: published, non-repost; public = is_public true OR NULL.

create or replace function public.trg_users_guard_post_counts()
returns trigger
language plpgsql
security definer
set search_path = 'public'
as $fn$
declare
  v_public bigint;
  v_total  bigint;
begin
  if new.public_posts_count is distinct from old.public_posts_count
     or new.posts_count is distinct from old.posts_count then
    select
      count(*) filter (where p.status = 'published'
                         and p.original_post_id is null
                         and (p.is_public is null or p.is_public = true)),
      count(*) filter (where p.status = 'published'
                         and p.original_post_id is null)
    into v_public, v_total
    from public.posts p
    where p.author_uid = new.uid;

    new.public_posts_count := coalesce(v_public, 0);
    new.posts_count        := coalesce(v_total, 0);
  end if;
  return new;
end $fn$;

drop trigger if exists users_guard_post_counts on public.users;
create trigger users_guard_post_counts
before update on public.users
for each row execute function public.trg_users_guard_post_counts();

create or replace function public.sync_user_counts(p_uid text)
returns table (public_posts bigint, total_posts bigint)
language plpgsql
security definer
set search_path = 'public'
as $fn$
declare
  v_public bigint;
  v_total  bigint;
begin
  if p_uid is null or p_uid = '' then return; end if;

  select
    count(*) filter (where p.status = 'published'
                       and p.original_post_id is null
                       and (p.is_public is null or p.is_public = true)),
    count(*) filter (where p.status = 'published'
                       and p.original_post_id is null)
  into v_public, v_total
  from public.posts p
  where p.author_uid = p_uid;

  v_public := coalesce(v_public, 0);
  v_total  := coalesce(v_total, 0);

  update public.users
  set public_posts_count = v_public,
      posts_count        = v_total
  where uid = p_uid;

  return query select v_public, v_total;
end $fn$;

grant execute on function public.sync_user_counts(text) to authenticated;
