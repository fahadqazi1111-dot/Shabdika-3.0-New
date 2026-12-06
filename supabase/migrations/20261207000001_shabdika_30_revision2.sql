-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — REVISION 2
--
-- 1. mark_story_viewed: reaction TOGGLE support (p_clear_reaction) — tapping
--    the story heart a second time removes the like and decrements the count.
-- 2. admin_add_custom_comment: Growth & Earnings can post a REAL comment with
--    a CUSTOM username + text on any post (is_ghost=true → tracked and removed
--    by Reset; ghost rows never touch the points economy).
-- 3. admin_add_ghost_comments: now increments posts.comments_count so the
--    post's comment badge matches what the comments sheet actually shows.
-- 4. get_daily_featured_post (Post of the Day):
--      • live selection uses a ROLLING 24h window (was: likes since UTC
--        midnight, which emptied out every morning and hid the day's real
--        top post)
--      • pinned override counts likes in the same window (was: ALL-TIME
--        likes shown as "likes today" — the wrong-count bug)
--      • stable tie-break (older post wins) matching the finalize job
-- ═══════════════════════════════════════════════════════════════════════════

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. Story reaction toggle
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.mark_story_viewed(
  p_story_id uuid,
  p_reaction text DEFAULT NULL::text,
  p_clear_reaction boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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

  if p_clear_reaction then
    -- TOGGLE OFF: remove my reaction entirely (view row stays, view count
    -- is untouched; reactions_count only drops when a reaction existed).
    insert into public.story_views (story_id, viewer_uid, viewer_name, viewer_image, reaction)
    values (p_story_id, v_uid, v_name, v_image, null)
    on conflict (story_id, viewer_uid) do update
      set reaction    = null,
          viewer_name = excluded.viewer_name,
          viewer_image = excluded.viewer_image;

    if v_seen and coalesce(v_old, '') <> '' then
      update public.stories
         set reactions_count = greatest(reactions_count - 1, 0)
       where id = p_story_id;
    end if;
    return;
  end if;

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
end $function$;

-- The old 2-arg overload must GO: two candidates make PostgREST raise
-- PGRST203 ("could not choose the best candidate") for EVERY call shape,
-- which would break all story views/likes. The single 3-arg function keeps
-- both client shapes working (p_clear_reaction defaults to false).
DROP FUNCTION IF EXISTS public.mark_story_viewed(uuid, text);

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. Admin custom comment (Growth & Earnings → Comments management)
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_add_custom_comment(
  p_post_id text,
  p_username text,
  p_content text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_name    text;
  v_content text;
  v_found   boolean;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;

  v_name    := coalesce(nullif(btrim(p_username), ''), '');
  v_content := coalesce(nullif(btrim(p_content), ''), '');
  if v_name = '' then raise exception 'COMMENT_NAME_REQUIRED::Enter a commenter name'; end if;
  if v_content = '' then raise exception 'COMMENT_CONTENT_REQUIRED::Enter the comment text'; end if;
  if char_length(v_name) > 40 then v_name := left(v_name, 40); end if;
  if char_length(v_content) > 1000 then v_content := left(v_content, 1000); end if;

  select exists (select 1 from public.posts where id = p_post_id) into v_found;
  if not v_found then raise exception 'Post not found'; end if;

  -- is_ghost = true → every reset path (post / user / global) removes it,
  -- the lookup counts it under ghost_comments, and the points trigger
  -- (handle_comment_points) skips ghost rows entirely.
  insert into public.comments
    (post_id, author_uid, author_name, author_image, content, is_ghost)
  values
    (p_post_id, 'ghost:' || gen_random_uuid()::text, v_name, null, v_content, true);

  update public.posts
     set comments_count = coalesce(comments_count, 0) + 1
   where id = p_post_id;

  insert into public.admin_injections(kind, target, amount, note, created_by)
    values ('custom_comment', p_post_id, 1, 'by ' || v_name, auth.uid()::text);

  return jsonb_build_object('ok', true, 'author', v_name);
end $function$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. Random ghost comments also count into posts.comments_count
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_add_ghost_comments(
  p_post_id text,
  p_count integer,
  p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_names  text[] := array['Ayesha','Fatima','Zainab','Hina','Sana','Maryam',
                           'Ali','Ahmed','Bilal','Usman','Hamza','Umar','Noor',
                           'Zoya','Mahnoor','Areeba','Kinza','Rida','Waleed','Ibrahim'];
  v_texts  text[] := array['Beautiful words ✨','So deep, loved it','This touched my heart',
                           'Great lines!','Wow, amazing 🔥','Keep writing more',
                           'Very well written','Soulful 🌙','Loved every word',
                           'MashaAllah, lovely','True indeed','Heartfelt lines',
                           'So relatable','Beautifully expressed','More power to you'];
  v_i int;
  v_post_author text;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if coalesce(p_count, 0) <= 0 then raise exception 'Count must be positive'; end if;
  select author_uid into v_post_author from public.posts where id = p_post_id;
  if not found then raise exception 'Post not found'; end if;

  for v_i in 1..p_count loop
    insert into public.comments
      (post_id, author_uid, author_name, author_image, content, is_ghost)
    values
      (p_post_id,
       'ghost:' || gen_random_uuid()::text,
       v_names[1 + floor(random() * array_length(v_names, 1))::int],
       null,
       v_texts[1 + floor(random() * array_length(v_texts, 1))::int],
       true);
  end loop;

  -- keep the post badge in sync with what the comments sheet shows
  update public.posts
     set comments_count = coalesce(comments_count, 0) + p_count
   where id = p_post_id;

  insert into public.admin_injections(kind, target, amount, note, created_by)
    values ('ghost_comments', p_post_id::text, p_count,
            coalesce(nullif(btrim(p_note), ''), 'admin ghost comments'),
            auth.uid()::text);

  return jsonb_build_object('ok', true, 'added', p_count);
end $function$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. Post of the Day — rolling 24h window + honest counts
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.get_daily_featured_post()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_row    RECORD;
  v_post   RECORD;
  v_day    DATE  := current_date;
  v_pinned TEXT;
  v_since  timestamptz := now() - INTERVAL '24 hours';
BEGIN
  SELECT nullif(value, '') INTO v_pinned
    FROM public.v3_settings WHERE key = 'pinned_featured_post_id' LIMIT 1;

  IF v_pinned IS NOT NULL THEN
    SELECT p.id, p.author_uid, p.title, p.caption, p.content, p.type,
           p.image_url, p.cover_image_url, p.video_url, p.audio_url,
           p.author_name, p.author_image,
           u.display_name AS author_name, u.photo_url AS author_image,
           (SELECT count(*) FROM public.engagements e
             WHERE e.target_id = p.id::TEXT AND e.type = 'like'
               AND e.created_at >= v_since)::INT AS day_likes
      INTO v_post
      FROM public.posts p
      LEFT JOIN public.users u ON u.uid = p.author_uid
     WHERE p.id = v_pinned AND p.status = 'published' AND p.is_deleted = FALSE;

    IF v_post.id IS NOT NULL THEN
      RETURN jsonb_build_object('found', TRUE, 'source', 'pinned',
        'finalized', FALSE, 'day', v_day::TEXT,
        'likes_count', COALESCE(v_post.day_likes, 0),
        'post', to_jsonb(v_post));
    END IF;
  END IF;

  SELECT * INTO v_row FROM public.featured_posts WHERE day = v_day LIMIT 1;
  IF v_row.id IS NOT NULL THEN
    SELECT p.id, p.author_uid, p.title, p.caption, p.content, p.type,
           p.image_url, p.cover_image_url, p.video_url, p.audio_url,
           p.author_name, p.author_image,
           u.display_name AS author_name, u.photo_url AS author_image,
           v_row.likes_count AS day_likes
      INTO v_post
      FROM public.posts p
      LEFT JOIN public.users u ON u.uid = p.author_uid
     WHERE p.id = v_row.post_id;
    RETURN jsonb_build_object('found', v_post.id IS NOT NULL, 'source', 'daily',
      'finalized', TRUE, 'day', v_day::TEXT, 'likes_count', v_row.likes_count,
      'post', CASE WHEN v_post.id IS NULL THEN NULL ELSE to_jsonb(v_post) END);
  END IF;

  -- LIVE selection: the post/Byte with the most likes received in the last
  -- 24 hours (rolling window — the previous midnight cut emptied out every
  -- morning and hid the day's real top post).
  WITH scored AS (
    SELECT p.id, p.author_uid, p.title, p.caption, p.content, p.type,
           p.image_url, p.cover_image_url, p.video_url, p.audio_url,
           p.created_at,
           coalesce(p.author_name, u.display_name, 'Writer') AS author_name,
           coalesce(p.author_image, u.photo_url) AS author_image,
           (SELECT count(*) FROM public.engagements e
             WHERE e.target_id = p.id::TEXT AND e.type = 'like'
               AND e.created_at >= v_since)::INT AS day_likes
      FROM public.posts p
      LEFT JOIN public.users u ON u.uid = p.author_uid
     WHERE p.status = 'published' AND p.is_deleted = FALSE
       AND p.author_uid IS NOT NULL
       AND EXISTS (SELECT 1 FROM public.engagements e
                    WHERE e.target_id = p.id::TEXT AND e.type = 'like'
                      AND e.created_at >= v_since)
  )
  SELECT * INTO v_post FROM scored
   ORDER BY day_likes DESC, created_at ASC
   LIMIT 1;

  RETURN jsonb_build_object('found', v_post.id IS NOT NULL, 'source', 'daily',
    'finalized', FALSE, 'day', v_day::TEXT,
    'likes_count', coalesce(v_post.day_likes, 0),
    'post', CASE WHEN v_post.id IS NULL THEN NULL ELSE to_jsonb(v_post) END);
END $function$;
