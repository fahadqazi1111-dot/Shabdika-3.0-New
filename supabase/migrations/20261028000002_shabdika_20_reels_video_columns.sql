-- ============================================================================
--  SHABDIKA 2.0 — REELS: video columns on posts
-- ============================================================================
--  Design: reels are normal posts with type='reel' — the whole social graph
--  (likes/comments/reposts/notifications/profile grids) works unchanged.
--    • video_url               → compressed 720p MP4 in the `post_media` bucket
--    • video_duration_seconds  → client-measured duration (cap 60 s)
--    • cover_image_url         → reused as the JPEG thumbnail (existing column)
--  Photos reuse cover_image_url only (type='photo') — no new columns needed.
-- ============================================================================

alter table public.posts add column if not exists video_url text;
alter table public.posts add column if not exists video_duration_seconds integer;
