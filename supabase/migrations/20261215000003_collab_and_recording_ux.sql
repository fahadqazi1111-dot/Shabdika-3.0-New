-- ═══════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — 2026-12-15c: Recording UX + Collaboration system
--
-- Part A — Podcast recordings:
--   1. recording_dismissed flag + live_recording_dismiss() — permanently
--      hide a failed/stopping attempt from the host's recoverable list.
--   2. live_recording_delete() — host deletes own recording, admin deletes
--      any; removes storage objects (video, thumb, chunks) then the row
--      (all dependents cascade).
--   3. live_recording_set_thumbnail() — lets the client backfill a
--      thumbnail for older saved recordings.
--
-- Part B — Collaboration:
--   4. posts.collaborator_uids / stories.collaborator_uids (text[]).
--   5. content_collaborators table (invites, pending/accepted/declined).
--   6. invite_collaborator() / respond_collab_invite() RPCs — server-side
--      validation + notifications (in-app; email returned to client).
-- ═══════════════════════════════════════════════════════════════════════

-- ───────────────────────────── Part A ─────────────────────────────

alter table public.live_sessions
  add column if not exists recording_dismissed boolean not null default false;

-- 1. Dismiss a failed/stopped recording attempt (host or admin only).
create or replace function public.live_recording_dismiss(p_session_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text;
  v_session public.live_sessions;
begin
  v_uid := auth.uid();
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then
    raise exception 'Recording not found';
  end if;
  if v_session.host_uid <> v_uid and not public.is_shabdika_admin() then
    raise exception 'Only the host can dismiss this recording attempt';
  end if;
  if v_session.recording_status = 'saved' or v_session.video_url is not null then
    raise exception 'Saved recordings cannot be dismissed';
  end if;

  update public.live_sessions
     set recording_dismissed = true
   where id = p_session_id;

  return jsonb_build_object('ok', true, 'id', p_session_id, 'dismissed', true);
end $$;

-- 2. Delete a recording: the host can delete their own, an admin any.
--    Storage objects (final video, thumbnail, per-host chunks) are removed
--    from the post_media bucket; the session row is deleted and every
--    dependent (hosts, chunks, comments, invites, viewers, likes) cascades.
create or replace function public.live_recording_delete(p_session_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text;
  v_session public.live_sessions;
  v_urls text[] := '{}';
  v_names text[] := '{}';
  u text;
  v_name text;
  v_removed int := 0;
begin
  v_uid := auth.uid();
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then
    raise exception 'Recording not found';
  end if;
  if v_session.host_uid <> v_uid and not public.is_shabdika_admin() then
    raise exception 'Only the host or an admin can delete this recording';
  end if;

  if v_session.video_url is not null and v_session.video_url <> '' then
    v_urls := array_append(v_urls, v_session.video_url);
  end if;
  if v_session.thumb_url is not null and v_session.thumb_url <> '' then
    v_urls := array_append(v_urls, v_session.thumb_url);
  end if;

  v_urls := v_urls || coalesce(
    (select array_agg(c.file_url) from public.live_recording_chunks c
      where c.session_id = p_session_id
        and c.file_url is not null and c.file_url <> ''),
    '{}');

  foreach u in array v_urls loop
    -- Public storage URL → object path inside the post_media bucket.
    if strpos(u, '/post_media/') > 0 then
      v_name := substr(u, strpos(u, '/post_media/') + length('/post_media/'));
      if strpos(v_name, '?') > 0 then
        v_name := substr(v_name, 1, strpos(v_name, '?') - 1);
      end if;
      if v_name <> '' then
        v_names := array_append(v_names, v_name);
      end if;
    end if;
  end loop;

  if array_length(v_names, 1) > 0 then
    delete from storage.objects
     where bucket_id = 'post_media'
       and name = any(v_names);
    get diagnostics v_removed = row_count;
  end if;

  delete from public.live_sessions where id = p_session_id;

  return jsonb_build_object(
    'ok', true,
    'deleted', p_session_id,
    'storage_removed', v_removed);
end $$;

-- 3. Backfill a thumbnail for an older saved recording (host or admin).
create or replace function public.live_recording_set_thumbnail(
  p_session_id uuid, p_thumb_url text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text;
  v_session public.live_sessions;
begin
  v_uid := auth.uid();
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then
    raise exception 'Recording not found';
  end if;
  if v_session.host_uid <> v_uid and not public.is_shabdika_admin() then
    raise exception 'Only the host or an admin can update this recording';
  end if;
  if coalesce(p_thumb_url, '') = '' then
    raise exception 'Thumbnail URL is required';
  end if;

  update public.live_sessions
     set thumb_url = p_thumb_url
   where id = p_session_id;

  return jsonb_build_object('ok', true, 'id', p_session_id,
                            'thumb_url', p_thumb_url);
end $$;

-- ───────────────────────────── Part B ─────────────────────────────

-- 4. Denormalized collaborator lists — every profile query can include
--    collaborative content with a single array-contains filter.
alter table public.posts
  add column if not exists collaborator_uids text[] not null default '{}';
alter table public.stories
  add column if not exists collaborator_uids text[] not null default '{}';

create index if not exists posts_collaborators_gin
  on public.posts using gin (collaborator_uids);
create index if not exists stories_collaborators_gin
  on public.stories using gin (collaborator_uids);

-- 5. Collaboration invitations.
create table if not exists public.content_collaborators (
  id uuid primary key default gen_random_uuid(),
  target_type text not null default 'post'
    check (target_type in ('post', 'story')),
  target_id text not null,
  user_uid text not null references public.users(uid) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'accepted', 'declined')),
  invited_by text not null references public.users(uid) on delete cascade,
  invitee_email text,
  created_at timestamptz not null default now(),
  responded_at timestamptz,
  unique (target_type, target_id, user_uid)
);

alter table public.content_collaborators enable row level security;

do $$
begin
  if not exists (select 1 from pg_policies
                  where schemaname = 'public'
                    and tablename = 'content_collaborators'
                    and policyname = 'collab_members_read') then
    create policy collab_members_read on public.content_collaborators
      for select to authenticated
      using (
        user_uid = auth.uid()::text
        or invited_by = auth.uid()::text
        or exists (select 1 from public.posts p
                    where p.id = content_collaborators.target_id
                      and p.author_uid = auth.uid()::text)
        or exists (select 1 from public.stories s
                    where s.id::text = content_collaborators.target_id
                      and s.author_uid = auth.uid()::text)
        or public.is_shabdika_admin()
      );
  end if;
end $$;

-- 6a. Invite a collaborator (creator of the post/story only).
--     Returns the invitee's email so the client can send the branded
--     invitation email (same pattern as live_invite_host).
create or replace function public.invite_collaborator(
  p_target_type text, p_target_id text, p_invitee_uid text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text;
  v_invitee public.users%rowtype;
  v_post public.posts%rowtype;
  v_story public.stories%rowtype;
  v_title text;
  v_inviter_name text;
  v_inviter_image text;
  v_row public.content_collaborators%rowtype;
begin
  v_uid := auth.uid();
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;
  if p_target_type not in ('post', 'story') then
    raise exception 'Invalid collaboration target';
  end if;
  if p_invitee_uid is null or p_invitee_uid = '' then
    raise exception 'Pick a collaborator first';
  end if;
  if p_invitee_uid = v_uid then
    raise exception 'You are already the creator of this content';
  end if;

  select * into v_invitee from public.users where uid = p_invitee_uid;
  if not found then
    raise exception 'User not found';
  end if;

  if p_target_type = 'post' then
    select * into v_post from public.posts where id = p_target_id;
    if not found then
      raise exception 'Post not found';
    end if;
    if v_post.author_uid <> v_uid then
      raise exception 'Only the creator can add collaborators';
    end if;
    if v_invitee.uid = any(v_post.collaborator_uids) then
      raise exception 'Already a collaborator on this content';
    end if;
    v_title := coalesce(nullif(v_post.title, ''),
                        nullif(v_post.caption, ''),
                        left(coalesce(v_post.content, ''), 60));
  else
    select * into v_story from public.stories where id::text = p_target_id;
    if not found then
      raise exception 'Story not found';
    end if;
    if v_story.author_uid <> v_uid then
      raise exception 'Only the creator can add collaborators';
    end if;
    if v_invitee.uid = any(v_story.collaborator_uids) then
      raise exception 'Already a collaborator on this story';
    end if;
    v_title := coalesce(left(nullif(v_story.content, ''), 60), 'their story');
  end if;

  insert into public.content_collaborators
    (target_type, target_id, user_uid, invited_by, invitee_email,
     status, created_at, responded_at)
  values
    (p_target_type, p_target_id, p_invitee_uid, v_uid, v_invitee.email,
     'pending', now(), null)
  on conflict (target_type, target_id, user_uid) do update
    set status = 'pending',
        invited_by = excluded.invited_by,
        invitee_email = excluded.invitee_email,
        created_at = now(),
        responded_at = null
  returning * into v_row;

  select display_name, photo_url
    into v_inviter_name, v_inviter_image
    from public.users where uid = v_uid;

  insert into public.notifications
    (recipient_uid, sender_uid, sender_name, sender_image, type,
     target_id, content)
  values
    (p_invitee_uid, v_uid, v_inviter_name, v_inviter_image,
     'collab_invite', p_target_id,
     coalesce(v_inviter_name, 'Someone') || ' invited you to collaborate on “'
       || coalesce(v_title, 'their content') || '”');

  return jsonb_build_object(
    'ok', true,
    'id', v_row.id,
    'invitee_email', v_row.invitee_email,
    'invitee_name', v_invitee.display_name,
    'inviter_name', v_inviter_name,
    'target_title', v_title);
end $$;

-- 6b. Accept / decline a collaboration invitation (invitee only).
--     On accept the collaborator uid is appended to the content's
--     collaborator_uids so it appears on their profile everywhere.
create or replace function public.respond_collab_invite(
  p_invite_id uuid, p_accept boolean)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text;
  v_inv public.content_collaborators%rowtype;
  v_creator text;
  v_title text;
begin
  v_uid := auth.uid();
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  select * into v_inv from public.content_collaborators where id = p_invite_id;
  if not found then
    raise exception 'Invitation not found';
  end if;
  if v_inv.user_uid <> v_uid then
    raise exception 'This invitation is not yours';
  end if;
  if v_inv.status <> 'pending' then
    raise exception 'This invitation was already handled';
  end if;

  update public.content_collaborators
     set status = case when p_accept then 'accepted' else 'declined' end,
         responded_at = now()
   where id = p_invite_id
   returning * into v_inv;

  if v_inv.target_type = 'post' then
    select author_uid into v_creator from public.posts where id = v_inv.target_id;
    if p_accept then
      update public.posts
         set collaborator_uids = (
               select coalesce(array_agg(distinct x), '{}')
                 from unnest(collaborator_uids || array[v_inv.user_uid]) x)
       where id = v_inv.target_id;
      select coalesce(nullif(title, ''), nullif(caption, ''),
                      left(coalesce(content, ''), 60))
        into v_title from public.posts where id = v_inv.target_id;
    end if;
  else
    select author_uid into v_creator from public.stories
     where id::text = v_inv.target_id;
    if p_accept then
      update public.stories
         set collaborator_uids = (
               select coalesce(array_agg(distinct x), '{}')
                 from unnest(collaborator_uids || array[v_inv.user_uid]) x)
       where id::text = v_inv.target_id;
      select coalesce(left(nullif(content, ''), 60), 'their story')
        into v_title from public.stories where id::text = v_inv.target_id;
    end if;
  end if;

  insert into public.notifications
    (recipient_uid, sender_uid, sender_name, sender_image, type,
     target_id, content)
  select
    v_creator, v_uid, u.display_name, u.photo_url,
    case when p_accept then 'collab_accepted' else 'collab_declined' end,
    v_inv.target_id,
    coalesce(u.display_name, 'Someone')
      || case when p_accept
              then ' accepted your collaboration on “'
              else ' declined your collaboration on ' end
      || coalesce(v_title, 'your content')
      || case when p_accept then '”' else '' end
  from public.users u
  where u.uid = v_uid;

  return jsonb_build_object(
    'ok', true,
    'accepted', p_accept,
    'target_type', v_inv.target_type,
    'target_id', v_inv.target_id);
end $$;

grant execute on function
  public.live_recording_dismiss(uuid),
  public.live_recording_delete(uuid),
  public.live_recording_set_thumbnail(uuid, text),
  public.invite_collaborator(text, text, text),
  public.respond_collab_invite(uuid, boolean)
  to authenticated;
