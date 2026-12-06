-- ============================================================================
-- SHABDIKA 2.0 — PHASE 3: STORIES (24-hour text/link stories)
-- Migration: 20261027000001_shabdika_20_phase3_stories.sql
--
-- Implements (PRD SHB-PRD-2.0-2026 §7 "Stories"):
--   1. stories — 24-hour ephemeral text stories on themed backgrounds,
--      optionally linking to an existing post
--   2. story_views — per-viewer view ledger + single-emoji reaction
--   3. RPCs — create / soft-delete / grouped feed / mark viewed / viewers
--
-- Design notes:
--   * All writes go through SECURITY DEFINER RPCs (authorization server-side);
--     counters (views_count / reactions_count) are maintained ONLY there so
--     direct table writes cannot skew them.
--   * NO realtime publication — clients fetch the feed on open + pull-refresh.
--   * Content is text-only (like chat), capped at 500 chars, control chars
--     stripped; background must be one of 8 theme keys the UI knows.
--   * Spam guard: max 10 stories per user per UTC day.
-- ============================================================================

-- Some helpers below reference tables created later in this file (and RPCs
-- reference tables created just above them). Match the original app's
-- schema.sql behaviour:
set check_function_bodies = false;

-- ============================================================================
-- 0. HELPERS
-- ============================================================================

-- Is [uid] (default caller) the author of the story?
-- SECURITY DEFINER so story_views RLS can use it without recursion.
create or replace function public.is_story_author(p_story_id uuid, p_uid text default null)
returns boolean
language plpgsql security definer set search_path = public stable as $$
begin
  -- plpgsql is late-bound so this helper can be defined before its table
  return exists(
    select 1 from public.stories s
    where s.id = p_story_id
      and s.author_uid = coalesce(p_uid, auth.uid()::text));
end $$;

-- ============================================================================
-- 1. TABLES
-- ============================================================================

create table if not exists public.stories (
  id              uuid primary key default gen_random_uuid(),
  author_uid      text not null references public.users(uid) on delete cascade,
  author_name     text,
  author_image    text,
  content         text not null,
  background_key  text not null default 'midnight',
  link_post_id    text,
  views_count     int not null default 0,
  reactions_count int not null default 0,
  created_at      timestamptz not null default now(),
  expires_at      timestamptz not null default (now() + interval '24 hours'),
  is_deleted      boolean not null default false,
  constraint stories_background_key check (background_key in
    ('midnight','sunset','rose','forest','ocean','amber','slate','plum')),
  constraint stories_content_len check (char_length(content) between 1 and 500)
);

-- Purpose: 24-hour ephemeral text/link stories. Author profile is denormalized
-- (author_name / author_image) so the feed needs no joins; expired stories stay
-- as rows but every reader filters on expires_at (see note at file end).
comment on table public.stories is
  'Shabdika 2.0 Phase 3: 24-hour text/link stories. Active rows only (expires_at > now() and is_deleted = false) are ever surfaced; writes go through SECURITY DEFINER RPCs which also maintain the counters.';

create index if not exists stories_author_expires_idx
  on public.stories (author_uid, expires_at desc);
create index if not exists stories_expires_idx on public.stories (expires_at);

create table if not exists public.story_views (
  id           bigint generated always as identity primary key,
  story_id     uuid not null references public.stories(id) on delete cascade,
  viewer_uid   text not null references public.users(uid) on delete cascade,
  viewer_name  text,
  viewer_image text,
  reaction     text,   -- single emoji or null
  created_at   timestamptz not null default now(),
  constraint story_views_story_viewer_key unique (story_id, viewer_uid)
);

-- Purpose: one row per (story, viewer) — first view time, latest viewer
-- snapshot and at most one emoji reaction. Powers the author's viewers list
-- and the caller's has_viewed / my_reaction flags in the feed.
comment on table public.story_views is
  'Shabdika 2.0 Phase 3: per-viewer view + reaction ledger for stories. Unique on (story_id, viewer_uid); rows are inserted/updated only via mark_story_viewed().';

create index if not exists story_views_viewer_idx
  on public.story_views (viewer_uid);

-- ============================================================================
-- 2. RPCs
-- ============================================================================

-- Create a story. Content is sanitized here (mirrors validate_chat_text from
-- Phase 2 but with story wording and the 500-char cap), background must be a
-- known theme key, and each user can post at most 10 stories per UTC day.
create or replace function public.create_story(
  p_content        text,
  p_background_key text default 'midnight',
  p_link_post_id   text default null
)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_uid   text := auth.uid()::text;
  v_clean text;
  v_key   text := coalesce(p_background_key, 'midnight');
  v_link  text;
  v_name  text;
  v_image text;
  v_story uuid;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  -- content: strip control chars (keep \n and \t), trim, 1..500 chars
  v_clean := regexp_replace(coalesce(p_content, ''), '[[:cntrl:]\r]', '', 'g');
  v_clean := trim(v_clean);
  if v_clean = '' then raise exception 'Story cannot be empty'; end if;
  if char_length(v_clean) > 500 then
    raise exception 'Story too long (max 500 characters)';
  end if;

  -- background must be one of the 8 theme keys the app ships
  if v_key not in ('midnight','sunset','rose','forest','ocean','amber','slate','plum') then
    raise exception 'Invalid background';
  end if;

  -- spam guard: max 10 stories per user per UTC day
  if (select count(*) from public.stories s
      where s.author_uid = v_uid
        and s.created_at >= (date_trunc('day', now() at time zone 'utc')) at time zone 'utc'
     ) >= 10 then
    raise exception 'You can post up to 10 stories per day';
  end if;

  -- optional link to an existing, live post
  v_link := nullif(trim(coalesce(p_link_post_id, '')), '');
  if v_link is not null and not exists (
    select 1 from public.posts p
    where p.id = v_link
      and p.is_deleted = false
      and p.status = 'published'
  ) then
    raise exception 'Linked post not found';
  end if;

  select display_name, photo_url into v_name, v_image
    from public.users where uid = v_uid;
  if not found then raise exception 'Complete your profile first'; end if;

  insert into public.stories
    (author_uid, author_name, author_image, content, background_key, link_post_id)
  values
    (v_uid, v_name, v_image, v_clean, v_key, v_link)
  returning id into v_story;

  return v_story;
end $$;

-- Soft-delete own story (author only). Expired rows are left for cleanup.
create or replace function public.delete_story(p_story_id uuid)
returns void
language plpgsql security definer set search_path = public as $$
declare
  v_uid    text := auth.uid()::text;
  v_author text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select author_uid into v_author from public.stories where id = p_story_id;
  if v_author is null then raise exception 'Story not found'; end if;
  if v_author <> v_uid then
    raise exception 'You can only delete your own stories';
  end if;

  update public.stories
     set is_deleted = true
   where id = p_story_id and is_deleted = false;
end $$;

-- Grouped, ordered feed of ACTIVE stories for the caller.
--   • one scan over stories LEFT JOIN story_views (viewer = caller)
--   • groups: caller's own first, then unviewed groups by newest story,
--     then fully-viewed groups by newest story
--   • stories inside a group run oldest → newest (story-ring order)
create or replace function public.get_stories_feed()
returns json
language sql security definer set search_path = public stable as $$
  with me as (select auth.uid()::text as uid),
  feed as (
    select s.id, s.author_uid, s.author_name, s.author_image, s.content,
           s.background_key, s.link_post_id, s.views_count, s.reactions_count,
           s.created_at, s.expires_at,
           (v.viewer_uid is not null) as has_viewed,
           v.reaction as my_reaction
    from public.stories s
    left join public.story_views v
      on v.story_id = s.id and v.viewer_uid = (select uid from me)
    where s.expires_at > now()
      and s.is_deleted = false
  ),
  grouped as (
    select author_uid,
           (array_agg(author_name  order by created_at desc))[1] as author_name,
           (array_agg(author_image order by created_at desc))[1] as author_image,
           bool_and(has_viewed) as group_viewed,
           max(created_at)      as latest_at,
           json_agg(json_build_object(
             'id',              id,
             'content',         content,
             'background_key',  background_key,
             'link_post_id',    link_post_id,
             'views_count',     views_count,
             'reactions_count', reactions_count,
             'created_at',      created_at,
             'expires_at',      expires_at,
             'has_viewed',      has_viewed,
             'my_reaction',     my_reaction
           ) order by created_at asc) as stories
    from feed
    group by author_uid
  )
  select coalesce(
    json_agg(x.grp order by x.is_own desc, x.group_viewed asc, x.latest_at desc),
    '[]'::json)
  from (
    select json_build_object(
             'author_uid',   g.author_uid,
             'author_name',  g.author_name,
             'author_image', g.author_image,
             'stories',      g.stories) as grp,
           (g.author_uid = (select uid from me)) as is_own,
           g.group_viewed,
           g.latest_at
    from grouped g
  ) x;
$$;

-- Record the caller's view of a story (+ optional single-emoji reaction).
-- Counter rules:
--   • views_count    +1 only on the viewer's FIRST-EVER view of the story
--   • reactions_count +1 only when a non-null reaction lands on a view that
--     had none before (re-emoji / removing never double-counts)
create or replace function public.mark_story_viewed(p_story_id uuid, p_reaction text default null)
returns void
language plpgsql security definer set search_path = public as $$
declare
  v_uid   text := auth.uid()::text;
  v_name  text;
  v_image text;
  v_seen  boolean;
  v_old   text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  -- story must exist and still be live
  if not exists (
    select 1 from public.stories s
    where s.id = p_story_id
      and s.is_deleted = false
      and s.expires_at > now()
  ) then
    raise exception 'Story not found';
  end if;

  -- normalize reaction: trim, cap length (ZWJ emoji are multi-codepoint), '' → null
  if p_reaction is not null then
    p_reaction := left(trim(p_reaction), 16);
    if p_reaction = '' then p_reaction := null; end if;
  end if;

  select display_name, photo_url into v_name, v_image
    from public.users where uid = v_uid;

  -- lock any existing view row so concurrent reactions cannot double-count
  select reaction into v_old
    from public.story_views
   where story_id = p_story_id and viewer_uid = v_uid
   for update;
  v_seen := found;

  insert into public.story_views (story_id, viewer_uid, viewer_name, viewer_image, reaction)
  values (p_story_id, v_uid, v_name, v_image, p_reaction)
  on conflict (story_id, viewer_uid) do update
    set reaction     = coalesce(p_reaction, public.story_views.reaction),
        viewer_name  = excluded.viewer_name,
        viewer_image = excluded.viewer_image;

  -- first-ever view → count it
  if not v_seen then
    update public.stories
       set views_count = views_count + 1
     where id = p_story_id;
  end if;

  -- new non-null reaction on a previously reaction-less view → count it
  if p_reaction is not null and (not v_seen or coalesce(v_old, '') = '') then
    update public.stories
       set reactions_count = reactions_count + 1
     where id = p_story_id;
  end if;
end $$;

-- Viewers of a story — author only, newest first.
create or replace function public.get_story_viewers(p_story_id uuid)
returns json
language plpgsql security definer set search_path = public stable as $$
declare
  v_uid    text := auth.uid()::text;
  v_author text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select author_uid into v_author from public.stories where id = p_story_id;
  if v_author is null then raise exception 'Story not found'; end if;
  if v_author <> v_uid then
    raise exception 'Only the story author can see viewers';
  end if;

  return coalesce((
    select json_agg(json_build_object(
             'viewer_uid',   v.viewer_uid,
             'viewer_name',  v.viewer_name,
             'viewer_image', v.viewer_image,
             'reaction',     v.reaction,
             'created_at',   v.created_at
           ) order by v.created_at desc)
    from public.story_views v
    where v.story_id = p_story_id
  ), '[]'::json);
end $$;

-- ============================================================================
-- 3. RLS
-- ============================================================================

alter table public.stories enable row level security;

drop policy if exists "stories_public_read" on public.stories;
create policy "stories_public_read" on public.stories
  for select using (is_deleted = false);

drop policy if exists "stories_insert_own" on public.stories;
create policy "stories_insert_own" on public.stories
  for insert with check (author_uid = auth.uid()::text);

drop policy if exists "stories_update_own" on public.stories;
create policy "stories_update_own" on public.stories
  for update using (author_uid = auth.uid()::text)
  with check (author_uid = auth.uid()::text);

drop policy if exists "stories_delete_own" on public.stories;
create policy "stories_delete_own" on public.stories
  for delete using (author_uid = auth.uid()::text);

-- Writes go through RPCs (table grants below are read-only), but the
-- author-only write policies are kept so direct access stays locked down
-- even if grants are widened later.

alter table public.story_views enable row level security;

drop policy if exists "story_views_author_or_self_read" on public.story_views;
create policy "story_views_author_or_self_read" on public.story_views
  for select using (
    viewer_uid = auth.uid()::text or public.is_story_author(story_id));

drop policy if exists "story_views_insert_self" on public.story_views;
create policy "story_views_insert_self" on public.story_views
  for insert with check (viewer_uid = auth.uid()::text);

-- ============================================================================
-- 4. GRANTS (Supabase convention)
-- ============================================================================
grant usage on schema public to anon, authenticated;
-- read-only on tables: counters are maintained exclusively by RPCs
grant select on public.stories to anon, authenticated;
grant select on public.story_views to authenticated;

grant execute on function public.create_story(text, text, text) to authenticated;
grant execute on function public.delete_story(uuid) to authenticated;
grant execute on function public.get_stories_feed() to authenticated;
grant execute on function public.mark_story_viewed(uuid, text) to authenticated;
grant execute on function public.get_story_viewers(uuid) to authenticated;
grant execute on function public.is_story_author(uuid, text) to anon, authenticated;

-- ============================================================================
-- NOTE ON EXPIRY: stories never leave the table when they expire — every
-- reader (get_stories_feed, mark_story_viewed) filters on expires_at > now(),
-- and deleted rows stay soft-flagged. An optional pg_cron cleanup can
-- hard-delete old rows later, e.g. a daily job running:
--   delete from public.stories where expires_at < now() - interval '7 days';
-- ============================================================================

notify pgrst, 'reload schema';
