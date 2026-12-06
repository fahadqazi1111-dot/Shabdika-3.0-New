-- ─────────────────────────────────────────────────────────────────────────────
-- Streak tracking + weekly activity stats
-- ─────────────────────────────────────────────────────────────────────────────

-- Add streak fields to users (safe to re-run).
ALTER TABLE public.users
  ADD COLUMN IF NOT EXISTS streak_days    INT  NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS last_post_date DATE;

-- Per-user ISO-week activity counters.
CREATE TABLE IF NOT EXISTS public.user_weekly_stats (
  uid            TEXT NOT NULL REFERENCES public.users(uid) ON DELETE CASCADE,
  week_start     DATE NOT NULL,
  posts_count    INT  NOT NULL DEFAULT 0,
  comments_count INT  NOT NULL DEFAULT 0,
  reposts_count  INT  NOT NULL DEFAULT 0,
  PRIMARY KEY (uid, week_start)
);

ALTER TABLE public.user_weekly_stats ENABLE ROW LEVEL SECURITY;

-- Each user can only read/write their own row.
DROP POLICY IF EXISTS "weekly_stats_own" ON public.user_weekly_stats;
CREATE POLICY "weekly_stats_own" ON public.user_weekly_stats
  FOR ALL USING (uid = auth.uid()::text);

-- ─────────────────────────────────────────────────────────────────────────────
-- RPC: atomically increment a single field for (uid, week_start).
-- SECURITY DEFINER so the client cannot bypass the single-field constraint.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.increment_weekly_stat(
  p_uid        TEXT,
  p_week_start DATE,
  p_field      TEXT
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_field = 'posts_count' THEN
    INSERT INTO public.user_weekly_stats (uid, week_start, posts_count)
    VALUES (p_uid, p_week_start, 1)
    ON CONFLICT (uid, week_start) DO UPDATE
      SET posts_count = user_weekly_stats.posts_count + 1;

  ELSIF p_field = 'comments_count' THEN
    INSERT INTO public.user_weekly_stats (uid, week_start, comments_count)
    VALUES (p_uid, p_week_start, 1)
    ON CONFLICT (uid, week_start) DO UPDATE
      SET comments_count = user_weekly_stats.comments_count + 1;

  ELSIF p_field = 'reposts_count' THEN
    INSERT INTO public.user_weekly_stats (uid, week_start, reposts_count)
    VALUES (p_uid, p_week_start, 1)
    ON CONFLICT (uid, week_start) DO UPDATE
      SET reposts_count = user_weekly_stats.reposts_count + 1;
  END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.increment_weekly_stat(TEXT, DATE, TEXT)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
