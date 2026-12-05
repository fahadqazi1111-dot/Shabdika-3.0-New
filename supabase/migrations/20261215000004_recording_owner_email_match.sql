-- ═══════════════════════════════════════════════════════════════════════
-- 20261215000004 — Recording management permission hardening
--
-- Root cause of "neither the admin nor the owner can delete a recording":
-- the permission check compared the session's stored host_uid ONLY against
-- auth.uid(). If the owner re-registered (new auth id, same email) or an
-- admin's is_admin flag sits on a users row whose uid differs from the
-- JWT sub, the check failed with 'Only the host or an admin can delete
-- this recording' — even though the person tapping delete really is the
-- owner/admin.
--
-- Fix:
--   1. is_shabdika_admin() — add a users-by-email branch (admin flag
--      honoured for the JWT email even if the uid differs).
--   2. New helper live_can_manage_recording(host_uid) — true when the
--      caller IS the host (by uid), shares the host's users.email (same
--      person, re-registered), or is an app admin.
--   3. live_recording_delete / dismiss / set_thumbnail use the helper.
-- ═══════════════════════════════════════════════════════════════════════

-- 1. Admin check: uid branch + email branch + staff_admins (unchanged).
create or replace function public.is_shabdika_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
    (select true from public.users u
      where u.uid = auth.uid()::text
        and (u.is_admin = true or u.role = 'admin')),
    (select true from public.users u
      where u.email is not null
        and lower(btrim(u.email)) = lower(coalesce(auth.jwt() ->> 'email', ''))
        and coalesce(auth.jwt() ->> 'email', '') <> ''
        and (u.is_admin = true or u.role = 'admin')),
    (select true from public.staff_admins s
      where s.is_active = true
        and s.kind = 'admin'
        and s.email is not null
        and lower(btrim(s.email)) = lower(coalesce(auth.jwt() ->> 'email', ''))),
    false);
$$;

-- 2. Shared ownership/admin check for recording management RPCs.
create or replace function public.live_can_manage_recording(p_host_uid text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_host_uid = auth.uid()::text
      or public.is_shabdika_admin()
      or (
        coalesce(auth.jwt() ->> 'email', '') <> ''
        and exists (
          select 1 from public.users h
          where h.uid = p_host_uid
            and h.email is not null
            and lower(btrim(h.email)) = lower(btrim(auth.jwt() ->> 'email'))));
$$;

-- 3a. Dismiss — same rules, broadened identity match.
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
  if not public.live_can_manage_recording(v_session.host_uid) then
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

-- 3b. Delete — same rules, broadened identity match.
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
  if not public.live_can_manage_recording(v_session.host_uid) then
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
    -- Supabase blocks direct SQL deletes on storage.objects through the
    -- storage.protect_delete trigger unless the session opts in via the
    -- storage.allow_delete_query setting. This deletion is deliberate,
    -- host/admin-gated and removes the row afterwards, so opt in for this
    -- transaction only. Without this the ENTIRE delete fails with 42501
    -- ('Direct deletion from storage tables is not allowed') — which made
    -- saved recordings impossible to delete for owners AND admins.
    perform set_config('storage.allow_delete_query', 'true', true);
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

-- 3c. Set thumbnail — same rules, broadened identity match.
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
  if not public.live_can_manage_recording(v_session.host_uid) then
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

-- Make sure PostgREST's schema cache picks the new definitions up.
notify pgrst, 'reload schema';
