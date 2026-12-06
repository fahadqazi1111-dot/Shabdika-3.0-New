-- Task 57 — Disk IO rescue round 2 (from live pg_stat_statements top readers).
--
-- Evidence (pg_stat_statements, project bgfkcspiofokvgkriptv, Nano compute):
--   posts WHERE reposted_by_uid = ?  ...  398,312 calls, full-table scans
--     (getRepostsStream poll + 7-day stats counters in profile screens)
--   posts WHERE is_evergreen = true  ...  100,487 calls, full-table scans
--     (getEvergreenPostsStream poll) — live count of evergreen rows is 0,
--     so every one of those scans reads 7.7k rows to return an empty list
--   engagements WHERE type='like' AND created_at >= ? ... profile weekly
--     stats — table has only pkey + (uid,post_id,type) unique indexes, so
--     this seq-scans all 21.6k engagement rows per call
--
-- All indexes are partial where sensible: tiny, cheap to maintain on
-- writes, and exactly matched to the hot predicates. Idempotent.

-- Repost lookups (reposts tab polls, 7-day counters, repost checks).
create index if not exists idx_posts_reposted_by
  on public.posts (reposted_by_uid, created_at desc)
  where reposted_by_uid is not null;

-- Evergreen feed poll: is_evergreen is almost always false, so this index
-- stays tiny and the poll becomes an instant empty index scan.
create index if not exists idx_posts_evergreen
  on public.posts (created_at desc)
  where is_evergreen;

-- Weekly stats: likes received this week.
create index if not exists idx_engagements_type_created
  on public.engagements (type, created_at desc);

analyze public.posts;
analyze public.engagements;
