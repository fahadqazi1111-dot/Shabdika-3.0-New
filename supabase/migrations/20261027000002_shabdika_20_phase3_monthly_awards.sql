-- ============================================================================
-- SHABDIKA 2.0 — PHASE 3: MONTHLY AWARDS (admin flow + user badge)
-- Migration: 20261027000002_shabdika_20_phase3_monthly_awards.sql
--
-- Implements (PRD SHB-PRD-2.0-2026 §3.2 "Monthly Awards"):
--   1. Extends the EXISTING public.monthly_awards table (created in
--      20261025000001_shabdika_20_phase1.sql) with the columns the award
--      flow needs: points, note, awarded_by. The table is NOT redefined.
--   2. award_monthly_award — admin-only SECURITY DEFINER RPC: verifies the
--      winner is a real user, writes the award row (goes public immediately
--      as status='published'), credits points via public.award_points
--      (ledger event 'monthly_award') and notifies the winner.
--   3. get_monthly_awards — public read of one user's awards (powers the
--      "Monthly Awards" badge on the Rewards screen). p_user_uid null → caller.
--   4. admin_list_monthly_awards — admin-only listing for one month, with
--      display_name / username / photo_url joined from public.users.
--
-- Design notes:
--   * Phase 1 table columns (reused as-is): id uuid, month date (first day
--     of the awarded month), category text, user_uid text, public_name text,
--     status text (pending | approved | published | revoked), approved_by,
--     approved_at, created_at. The RPC maps (p_year, p_month) onto
--     month = make_date(p_year, p_month, 1).
--   * Idempotency: Phase 1's unique index monthly_awards_unique on
--     (month, category, coalesce(user_uid, public_name)) already enforces
--     one award per (user, category, year, month) — it is reused; a repeat
--     call is a silent no-op.
--   * Categories are the PRD §3.2 set. The Phase 1 comment spelled two of
--     them differently (writer_of_month / best_voice) but no constraint was
--     ever created — this migration is the first enforcement.
--   * Points land in points_ledger with event_type 'monthly_award', which
--     the Rewards screen already knows how to label and icon.
-- ============================================================================

set check_function_bodies = false;

-- ============================================================================
-- 0. HELPER (mirrors Phase 2 — safe to re-run)
-- ============================================================================

create or replace function public.is_shabdika_admin()
returns boolean
language sql security definer set search_path = public stable as $$
  select coalesce(
    (select true from public.users u where u.uid = auth.uid()::text and u.is_admin = true),
    false);
$$;

-- ============================================================================
-- 1. TABLE EXTENSION (Phase 1 table is kept; only missing columns are added)
-- ============================================================================

alter table public.monthly_awards add column if not exists points int default 50;
alter table public.monthly_awards add column if not exists note    text;
alter table public.monthly_awards add column if not exists awarded_by text;

create index if not exists monthly_awards_user_idx on public.monthly_awards (user_uid);

comment on table public.monthly_awards is
  'Shabdika 2.0 monthly awards (PRD §3.2): one row per user per category per month. month holds the first day of the awarded month; status published = live. Rows are written only via award_monthly_award() (admin-only); the Phase 1 unique index monthly_awards_unique keeps (user, category, month) idempotent.';

-- The award flow is the ONLY writer of this table (SECURITY DEFINER RPC).
-- Tighten the Phase 1 blanket authenticated-write policy so the badge data
-- users now see cannot be forged by direct REST inserts. Old clients never
-- wrote this table (it had no UI before Phase 3), so this is additive-safe.
drop policy if exists monthly_awards_write on public.monthly_awards;
create policy monthly_awards_write on public.monthly_awards
  for all to authenticated
  using (public.is_shabdika_admin())
  with check (public.is_shabdika_admin());

-- ============================================================================
-- 2. RPCs
-- ============================================================================

-- Admin awards a monthly award. Verifies admin + category + month/year +
-- target user, writes the award (public immediately), credits points via
-- public.award_points and notifies the winner. Idempotent per
-- (user, category, year, month) — a repeat call is a silent no-op.
create or replace function public.award_monthly_award(
  p_user_uid text,
  p_category text,
  p_year     int,
  p_month    int,
  p_points   int default 50,
  p_note     text default null
) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_admin  text := auth.uid()::text;
  v_name   text;
  v_label  text;
  v_note   text;
  v_points int;
  v_month  date;
  v_award  uuid;
begin
  if v_admin is null then raise exception 'Not authenticated'; end if;
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins can give monthly awards';
  end if;

  if p_category not in ('writer_of_the_month','consistent_writer',
                        'community_champion','rising_writer','best_voice_creator') then
    raise exception 'Invalid award category';
  end if;
  if p_month is null or p_month < 1 or p_month > 12 then
    raise exception 'Month must be between 1 and 12';
  end if;
  if p_year is null or p_year < 2024 or p_year > 2100 then
    raise exception 'Year must be between 2024 and 2100';
  end if;

  v_points := coalesce(p_points, 50);
  if v_points < 1 or v_points > 10000 then
    raise exception 'Points must be between 1 and 10000';
  end if;

  -- optional note: trim, cap at 500, '' -> null
  v_note := nullif(left(trim(coalesce(p_note, '')), 500), '');

  -- target user must exist; snapshot the display name for the record
  select display_name into v_name from public.users where uid = p_user_uid;
  if not found then raise exception 'User not found'; end if;

  v_month := make_date(p_year, p_month, 1);
  v_label := case p_category
    when 'writer_of_the_month' then 'Writer of the Month'
    when 'consistent_writer'   then 'Consistent Writer'
    when 'community_champion'  then 'Community Champion'
    when 'rising_writer'       then 'Rising Writer'
    else 'Best Voice Creator'
  end;

  -- idempotent: one award per (user, category, month) — monthly_awards_unique
  if exists (
    select 1 from public.monthly_awards
    where month = v_month and category = p_category and user_uid = p_user_uid
  ) then
    return;
  end if;

  begin
    insert into public.monthly_awards
      (month, category, user_uid, public_name, status,
       approved_by, approved_at, points, note, awarded_by)
    values
      (v_month, p_category, p_user_uid, coalesce(nullif(trim(v_name), ''), 'Writer'),
       'published', v_admin, now(), v_points, v_note, v_admin)
    returning id into v_award;
  exception when unique_violation then
    return; -- concurrent duplicate: same idempotent no-op
  end;

  -- Points ledger (event 'monthly_award', idempotent via its own unique index)
  perform public.award_points(
    p_user_uid, 'monthly_award', v_points,
    format('%s-%s-%s', p_category, p_year, p_month),
    format('Monthly award: %s (%s %s)', v_label, trim(to_char(v_month, 'Month')), p_year));

  -- In-app notification (same column set the Phase 1 triggers use)
  insert into public.notifications
    (recipient_uid, sender_uid, sender_name, type, target_id, content)
  values
    (p_user_uid, v_admin, 'Team Shabdika', 'leaderboard', v_award::text,
     format('Aapko %s award mila hai! 🏆', v_label));
end $$;

-- One user's monthly awards (badge data). Public read; p_user_uid null →
-- caller. Only published awards surface; revoked ones never show.
create or replace function public.get_monthly_awards(p_user_uid text default null)
returns json
language sql security definer set search_path = public stable as $$
  select coalesce(json_agg(json_build_object(
           'category',   a.category,
           'year',       extract(year  from a.month)::int,
           'month',      extract(month from a.month)::int,
           'points',     a.points,
           'note',       a.note,
           'awarded_at', coalesce(a.approved_at, a.created_at)
         ) order by a.month desc, a.created_at desc), '[]'::json)
  from public.monthly_awards a
  where a.user_uid = coalesce(p_user_uid, auth.uid()::text)
    and a.status = 'published';
$$;

-- Admin listing for one month, with profile info joined from users.
create or replace function public.admin_list_monthly_awards(p_year int, p_month int)
returns json
language plpgsql security definer set search_path = public stable as $$
begin
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins can list monthly awards';
  end if;
  if p_month is null or p_month < 1 or p_month > 12 then
    raise exception 'Month must be between 1 and 12';
  end if;
  if p_year is null or p_year < 2024 or p_year > 2100 then
    raise exception 'Year must be between 2024 and 2100';
  end if;

  return coalesce((
    select json_agg(json_build_object(
             'id',           a.id,
             'category',     a.category,
             'year',         extract(year  from a.month)::int,
             'month',        extract(month from a.month)::int,
             'user_uid',     a.user_uid,
             'public_name',  a.public_name,
             'display_name', u.display_name,
             'username',     u.username,
             'photo_url',    u.photo_url,
             'points',       a.points,
             'note',         a.note,
             'status',       a.status,
             'awarded_by',   a.awarded_by,
             'awarded_at',   coalesce(a.approved_at, a.created_at)
           ) order by a.created_at desc)
    from public.monthly_awards a
    left join public.users u on u.uid = a.user_uid
    where a.month = make_date(p_year, p_month, 1)
  ), '[]'::json);
end $$;

-- ============================================================================
-- 3. GRANTS (Supabase convention)
-- ============================================================================

grant execute on function public.award_monthly_award(text, text, int, int, int, text) to authenticated;
grant execute on function public.get_monthly_awards(text) to anon, authenticated;
grant execute on function public.admin_list_monthly_awards(int, int) to authenticated;

-- ============================================================================
-- DONE — Phase 3 monthly awards complete.
-- ============================================================================

notify pgrst, 'reload schema';
