-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 revision 9 — admin moderation REAL-TIME propagation
--
-- Adds public.users to the supabase_realtime publication so the client can
-- subscribe to its OWN row (SupabaseService.watchOwnProfileRow, filter
-- uid=eq.{ownUid}) and apply admin restrict / unrestrict / suspend /
-- unsuspend changes within ~1 second of the admin RPC committing —
-- WITHOUT a re-login.
--
-- Idempotency note: this was already applied live via the Management API.
-- Re-running `alter publication ... add table` on an existing member raises
-- a duplicate_object error; `alter publication ... drop table` first is not
-- safe under concurrency, so guard with a catalog check.
-- ═══════════════════════════════════════════════════════════════════════════

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'users'
  ) then
    alter publication supabase_realtime add table public.users;
  end if;
end $$;
