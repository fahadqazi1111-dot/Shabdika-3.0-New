-- Task 55 — Admin-managed Background Music (BGM)
--
-- The 17 hardcoded demo tracks (Kevin MacLeod catalog + post_media/bgm/*.mp3)
-- are removed. Background music is now fully admin-managed:
--   • The live catalog = the `bgm_tracks` table + files in
--     post_media/bgm/<category-slug>/...
--   • Admin adds/removes tracks from the dashboard's "Background Music" page.
--
-- NOTE: a `bgm_tracks` table already existed in the live project (created via
-- the dashboard, never tracked here). This migration is IDEMPOTENT and simply
-- aligns it with the admin manager's needs:
--   existing: id, title, artist, category, file_path, duration_seconds,
--             sort_order, is_active, created_by, created_at
--   added:    public_url (playback URL), file_size_bytes

-- ── 1. Columns ────────────────────────────────────────────────────────────
ALTER TABLE public.bgm_tracks ADD COLUMN IF NOT EXISTS public_url text;
ALTER TABLE public.bgm_tracks ADD COLUMN IF NOT EXISTS file_size_bytes bigint;

-- Backfill any pre-existing rows (table was empty in production, but keep
-- this idempotent for other environments).
UPDATE public.bgm_tracks
SET public_url =
  'https://bgfkcspiofokvgkriptv.supabase.co/storage/v1/object/public/post_media/'
  || file_path
WHERE (public_url IS NULL OR public_url = '')
  AND coalesce(file_path, '') <> '';

CREATE INDEX IF NOT EXISTS bgm_tracks_category_idx
  ON public.bgm_tracks (category, sort_order, created_at DESC);

-- ── 2. RLS: everyone reads active rows, the admin dashboard writes ───────
-- (Same UI-gated model the announcements feature already uses.)
ALTER TABLE public.bgm_tracks ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "bgm_tracks_public_read" ON public.bgm_tracks;
CREATE POLICY "bgm_tracks_public_read" ON public.bgm_tracks
  FOR SELECT TO public
  USING (is_active = true);

DROP POLICY IF EXISTS "bgm_tracks_insert" ON public.bgm_tracks;
CREATE POLICY "bgm_tracks_insert" ON public.bgm_tracks
  FOR INSERT TO public
  WITH CHECK (true);

DROP POLICY IF EXISTS "bgm_tracks_update" ON public.bgm_tracks;
CREATE POLICY "bgm_tracks_update" ON public.bgm_tracks
  FOR UPDATE TO public
  USING (true)
  WITH CHECK (true);

DROP POLICY IF EXISTS "bgm_tracks_delete" ON public.bgm_tracks;
CREATE POLICY "bgm_tracks_delete" ON public.bgm_tracks
  FOR DELETE TO public
  USING (true);

-- ── 3. Storage: allow the admin UI to upload/remove files under bgm/ ─────
-- (post_media is publicly readable and authenticated-writable; the staff/PIN
--  super-admin may have NO session, so these mirror the existing
--  "Allow admin announcements upload" public policy model.)
DROP POLICY IF EXISTS "Allow bgm upload" ON storage.objects;
CREATE POLICY "Allow bgm upload" ON storage.objects
  FOR INSERT TO public
  WITH CHECK (
    bucket_id = 'post_media'
    AND (storage.foldername(name))[1] = 'bgm'
  );

DROP POLICY IF EXISTS "Allow bgm delete" ON storage.objects;
CREATE POLICY "Allow bgm delete" ON storage.objects
  FOR DELETE TO public
  USING (
    bucket_id = 'post_media'
    AND (storage.foldername(name))[1] = 'bgm'
  );

-- ── 4. Demo track cleanup ────────────────────────────────────────────────
-- The 17 demo files under bgm/ were deleted via the Storage REST API
-- (this project runs storage.protect_delete() which blocks direct SQL
-- deletes from storage.objects). The app itself never touches these rows —
-- removal of admin-managed tracks goes through the Storage API.
