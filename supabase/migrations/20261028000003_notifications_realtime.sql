-- ============================================================================
--  SHABDIKA 2.0 — notifications realtime (incoming call ring + live banners)
-- ============================================================================
--  The app listens for postgres_changes INSERT events on public.notifications
--  (channel public:notifications:user:$uid) to open the full-screen incoming
--  call UI with ring tone + haptics on the callee side. postgres_changes only
--  delivers events for tables that are members of the supabase_realtime
--  publication — notifications was MISSING from it, so foreground ringing
--  never fired (one of the root causes of "calls not functional").
--
--  Applied live via Management API on 2026-10-27 (verified: publication now
--  contains notifications). This file is the source-of-truth record; the DO
--  block makes it safe to re-run.
-- ============================================================================

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'notifications'
  ) then
    alter publication supabase_realtime add table public.notifications;
  end if;
end $$;
