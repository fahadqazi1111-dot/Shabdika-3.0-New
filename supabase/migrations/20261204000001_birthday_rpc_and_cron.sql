-- ============================================================================
-- SHABDIKA 3.0 — birthday RPC + daily flush wiring (live-DB parity)
-- ============================================================================
-- Applied to production on 2026-12-04 via the Management API. Committed here
-- so the repository stays the source of truth.
--
-- 1. is_user_birthday_today(p_uid)  — privacy-safe boolean RPC the profile
--    header calls for the Happy Birthday pill / balloons (raw DOB never
--    leaves the DB). The Dart side (lib/screens/home_screen.dart
--    _checkBirthday) referenced this RPC but it had never been created —
--    the celebration silently never triggered.
--
-- 2. birthday-flush-daily pg_cron job — flush_birthday_queue() (in-app
--    "Happy Birthday" notification + birthday email queue, gated by
--    v3_settings.birthday_notifications_enabled / birthday_emails_enabled)
--    existed but nothing scheduled it. Runs 00:05 daily, idempotent
--    (deduped per year inside the function).
-- ============================================================================

create or replace function public.is_user_birthday_today(p_uid text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.users u
    where u.uid = p_uid
      and u.date_of_birth is not null
      and (
        to_char(u.date_of_birth, 'MM-DD') = to_char(now(), 'MM-DD')
        or (to_char(now(), 'MM-DD') = '03-01'
            and to_char(u.date_of_birth, 'MM-DD') = '02-29'
            and not (  -- proper leap-year check (matches flush_birthday_queue)
              (date_part('year', now())::int % 4 = 0)
              and (date_part('year', now())::int % 100 <> 0
                   or date_part('year', now())::int % 400 = 0)))
      )
  );
$$;

grant execute on function public.is_user_birthday_today(text) to authenticated;

-- schedule (no-op if it already exists; pg_cron 1.4+ returns existing job)
select cron.schedule('birthday-flush-daily', '5 0 * * *', $$select public.flush_birthday_queue();$$);

notify pgrst, 'reload schema';
