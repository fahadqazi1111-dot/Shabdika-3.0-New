-- ═════════════════════════════════════════════════════════════════════════
-- SHABDIKA 3.0 — REVISION 4: FOUNDING MEMBER BADGE
-- The first 100 accounts ever created on Shabdika earn the permanent
-- "Founding Member • Since 2026" profile badge.
-- ═════════════════════════════════════════════════════════════════════════

-- is_founding_member(p_uid) — TRUE when the account is among the first 100
-- rows of public.users by creation time (created_at asc, uid asc as the
-- deterministic tie-break). SECURITY DEFINER so any signed-in user can ask
-- it about any profile (the badge shows on every profile, not just their own).
create or replace function public.is_founding_member(p_uid text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  SELECT EXISTS (
    SELECT 1 FROM (
      SELECT uid
      FROM public.users
      ORDER BY created_at ASC NULLS LAST, uid ASC
      LIMIT 100
    ) f
    WHERE f.uid = p_uid
  );
$$;

grant execute on function public.is_founding_member(text) to authenticated;

-- Speeds up the LIMIT 100 window scan on the users table.
create index if not exists idx_users_created_at on public.users (created_at asc);
