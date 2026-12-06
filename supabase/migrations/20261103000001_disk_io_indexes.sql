-- Task 56 — Disk IO budget rescue (response to Supabase "Disk IO Budget" warning email).
--
-- WHY: the Supabase email (project bgfkcspiofokvgkriptv) reports the Disk IO
-- Budget draining. Diagnosis: the `posts` table (7.5k+ rows, wide rows with
-- long poetry text) had NO read indexes at all. Every feed poll — For You,
-- Audio/Voice, Reels — and every profile grid ran a FULL SEQUENTIAL SCAN of
-- the whole table (reading every row + TOAST pages) plus a top-N sort, and
-- the app polls several times a minute per open device. The follow graph and
-- comments were equally unindexed.
--
-- FIX: add the indexes that cover every hot query the app actually runs.
-- All statements are idempotent (IF NOT EXISTS), safe to re-run, and the
-- whole script takes well under a second at this table size.
--
-- Verified hot queries (from lib/services/supabase_service.dart):
--   posts ORDER BY created_at DESC LIMIT 50              (For You feed, every poll)
--   posts WHERE type='audio'|'reel' ORDER BY created_at  (Voice + Reels feeds)
--   posts WHERE author_uid=? ORDER BY created_at DESC    (profile grids/pagers)
--   follows WHERE follower_uid=? / WHERE following_uid=? (feed privacy filter,
--                                                         follow lists, points)
--   follow_requests WHERE target_uid=?                   (requests badge/sheet)
--   comments WHERE post_id=? ORDER BY created_at         (comment sheets)
--   comment_likes WHERE comment_id=? / WHERE user_id=?   (like toggles)

-- ── posts ────────────────────────────────────────────────────────────────────
create index if not exists idx_posts_created_at
  on public.posts (created_at desc);

create index if not exists idx_posts_type_created
  on public.posts (type, created_at desc);

create index if not exists idx_posts_author_created
  on public.posts (author_uid, created_at desc);

-- ── follow graph ─────────────────────────────────────────────────────────────
create index if not exists idx_follows_follower
  on public.follows (follower_uid);

create index if not exists idx_follows_following
  on public.follows (following_uid);

create index if not exists idx_follow_requests_target
  on public.follow_requests (target_uid, created_at desc);

-- ── comments ─────────────────────────────────────────────────────────────────
create index if not exists idx_comments_post_time
  on public.comments (post_id, created_at desc);

create index if not exists idx_comments_author
  on public.comments (author_uid);

create index if not exists idx_comment_likes_comment
  on public.comment_likes (comment_id);

create index if not exists idx_comment_likes_user
  on public.comment_likes (user_id);

-- Refresh planner statistics so the new indexes are picked up immediately.
analyze public.posts;
analyze public.follows;
analyze public.follow_requests;
analyze public.comments;
analyze public.comment_likes;
