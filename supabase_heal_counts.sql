-- ═══════════════════════════════════════════════════════════════════════════
-- TASK 46 — ONE-TIME SOCIAL COUNT HEAL
-- Run ONCE in: Supabase Dashboard → SQL Editor → paste → RUN
--
-- Kya karta hai: jab kabhi "like" save hota tha par counter RPC fail ho jata
-- tha, posts.likes_count / posts.reposts_count hamesha ke liye peeche reh
-- jate the (heart filled, count stuck). Ye script dono counters ko unke
-- SOURCE OF TRUTH se dobara sync karta hai:
--   • likes_count   = engagements table ki asli like rows
--   • reposts_count = posts table ki asli repost rows
-- App side (Task 46) ab har toggle ke baad khud recount karke fix karta hai,
-- ye script purani drift ko ek baar mein theek kar deta hai.
-- ═══════════════════════════════════════════════════════════════════════════

-- 1) Heal likes: counter = actual engagement rows
UPDATE posts p
SET likes_count = COALESCE(sub.cnt, 0)
FROM (
  SELECT target_id, COUNT(*)::int AS cnt
  FROM engagements
  WHERE type = 'like'
  GROUP BY target_id
) sub
WHERE p.id = sub.target_id
  AND p.likes_count IS DISTINCT FROM sub.cnt;

-- 2) Heal reposts: counter = actual repost rows
UPDATE posts p
SET reposts_count = COALESCE(sub.cnt, 0)
FROM (
  SELECT original_post_id, COUNT(*)::int AS cnt
  FROM posts r
  WHERE r.original_post_id IS NOT NULL
    AND r.is_original = false
    AND r.is_deleted = false
  GROUP BY original_post_id
) sub
WHERE p.id = sub.original_post_id
  AND p.reposts_count IS DISTINCT FROM sub.cnt;

-- 3) Heal orphan counters: counter > 0 but NO source rows at all
--    (pass-1 subquery in issues rows hi nahi to wo post touch nahi hota)
UPDATE posts p
SET likes_count = 0
WHERE p.likes_count <> 0
  AND NOT EXISTS (
    SELECT 1 FROM engagements e
    WHERE e.target_id = p.id AND e.type = 'like'
  );

UPDATE posts p
SET reposts_count = 0
WHERE p.reposts_count <> 0
  AND NOT EXISTS (
    SELECT 1 FROM posts r
    WHERE r.original_post_id = p.id
      AND r.is_original = false
      AND r.is_deleted = false
  );

-- 4) Self-check: kitni rows badli (0 aa to bhi sahi — sab already sync tha)
SELECT
  'heal complete' AS status,
  (SELECT COUNT(*) FROM posts WHERE likes_count < 0) AS bad_like_rows,
  (SELECT COUNT(*) FROM posts WHERE reposts_count < 0) AS bad_repost_rows,
  (SELECT COUNT(*) FROM posts p WHERE p.likes_count <> 0 AND NOT EXISTS
     (SELECT 1 FROM engagements e WHERE e.target_id = p.id AND e.type = 'like')) AS orphan_like_counters,
  (SELECT COUNT(*) FROM posts p WHERE p.reposts_count <> 0 AND NOT EXISTS
     (SELECT 1 FROM posts r WHERE r.original_post_id = p.id AND r.is_original = false AND r.is_deleted = false)) AS orphan_repost_counters;
