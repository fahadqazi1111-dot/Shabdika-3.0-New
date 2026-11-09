-- =========================================================================
-- Share to Story (Task 59) — Instagram-style "add a post/reel to story"
--
--   • stories.shared_post_id  → post embedded (and playable) inside the story
--   • create_post_share_story RPC — validates the post is shareable, bumps
--     shares_count, records the rewards share, notifies the original author
--   • get_stories_feed now carries the shared-post snapshot so the story
--     viewer can render the card without an extra fetch
--   • snapshot disappears automatically when the post is deleted,
--     unpublished or made private (privacy-safe join)
-- =========================================================================

alter table public.stories
  add column if not exists shared_post_id text
  references public.posts (id) on delete set null;

create index if not exists idx_stories_shared_post
  on public.stories (shared_post_id)
  where shared_post_id is not null;

-- ── RPC: share a post/reel to your story ──────────────────────────────────
create or replace function public.create_post_share_story(p_post_id text)
returns uuid
language plpgsql
security definer
set search_path = 'public'
as $$
declare
  v_uid   text := auth.uid()::text;
  v_name  text;
  v_image text;
  v_label text;
  v_story uuid;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  -- the post must exist, be live, published and visible to the sharer
  if not exists (
    select 1 from public.posts p
    where p.id = p_post_id
      and p.is_deleted = false
      and p.status = 'published'
      and (p.is_public = true or p.author_uid = v_uid)
  ) then
    raise exception 'This post cannot be shared to a story';
  end if;

  -- profile guard (same as create_story)
  select display_name, photo_url into v_name, v_image
    from public.users where uid = v_uid;
  if not found then
    raise exception 'Complete your profile first';
  end if;

  -- spam guard: same 10-stories-per-UTC-day budget as create_story
  if (select count(*) from public.stories s
      where s.author_uid = v_uid
        and s.created_at >= (date_trunc('day', now() at time zone 'utc')) at time zone 'utc'
     ) >= 10 then
    raise exception 'You can post up to 10 stories per day';
  end if;

  -- stories.content has a >= 1 char DB check; store the post snippet as the
  -- story text (the viewer hides it behind the embedded card anyway)
  select coalesce(
           nullif(left(trim(coalesce(p.title, '')), 120), ''),
           nullif(left(trim(coalesce(p.content, '')), 120), ''),
           ' ')
    into v_label
    from public.posts p
    where p.id = p_post_id;

  insert into public.stories
    (author_uid, author_name, author_image, content, background_key,
     link_post_id, shared_post_id)
  values
    (v_uid, v_name, v_image, v_label, 'midnight', p_post_id, p_post_id)
  returning id into v_story;

  -- count it as a share (same counter the share sheet bumps)
  begin
    update public.posts
       set shares_count = coalesce(shares_count, 0) + 1
     where id = p_post_id;
  exception when others then null;
  end;

  -- feed the rewards ledger (idempotent server logic; never fail the story)
  begin
    perform public.record_share(v_uid, p_post_id);
  exception when others then null;
  end;

  -- tell the original author (skip self-shares)
  insert into public.notifications
    (recipient_uid, sender_uid, sender_name, sender_image, type, target_id,
     content, is_read, count)
  select p.author_uid, v_uid, v_name, v_image, 'story_share', p_post_id,
         v_name || ' shared your post to their story', false, 1
    from public.posts p
    where p.id = p_post_id
      and p.author_uid <> v_uid;

  return v_story;
end $$;

-- ── get_stories_feed — now carries the embedded post snapshot ─────────────
create or replace function public.get_stories_feed()
returns json
language sql
stable
security definer
set search_path = 'public'
as $$
  with me as (select auth.uid()::text as uid),
  feed as (
    select s.id, s.author_uid, s.author_name, s.author_image, s.content,
           s.background_key, s.link_post_id, s.shared_post_id,
           s.views_count, s.reactions_count,
           s.created_at, s.expires_at,
           (v.viewer_uid is not null) as has_viewed,
           v.reaction as my_reaction,
           sp.type   as sp_type,
           sp.title  as sp_title,
           left(sp.content, 220) as sp_content,
           sp.image_url  as sp_image,
           sp.cover_image_url as sp_cover,
           sp.video_url  as sp_video,
           sp.audio_url  as sp_audio,
           sp.author_name as sp_author_name,
           sp.author_image as sp_author_image,
           sp.author_username as sp_author_username,
           sp.author_is_verified as sp_author_verified
    from public.stories s
    left join public.story_views v
      on v.story_id = s.id and v.viewer_uid = (select uid from me)
    left join public.posts sp
      on sp.id = s.shared_post_id
     and sp.is_deleted = false
     and sp.status = 'published'
     and (sp.is_public = true or sp.author_uid = s.author_uid)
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
             'shared_post_id',  shared_post_id,
             'sp_type',         sp_type,
             'sp_title',        sp_title,
             'sp_content',      sp_content,
             'sp_image',        sp_image,
             'sp_cover',        sp_cover,
             'sp_video',        sp_video,
             'sp_audio',        sp_audio,
             'sp_author_name',  sp_author_name,
             'sp_author_image', sp_author_image,
             'sp_author_username', sp_author_username,
             'sp_author_verified', sp_author_verified,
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
