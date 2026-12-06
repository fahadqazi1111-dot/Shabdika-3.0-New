-- ============================================================================
-- SHABDIKA 2.0 — SECURITY HARDENING (final verification pass)
-- Migration: 20261027000004_shabdika_20_security_hardening.sql
--
-- Closes the deferred Phase-1 gap ("admin gating enforced in-app;
-- hardening planned Phase 2" — phase1 §17 comment) so that PRD §14/§18
-- hold end-to-end:
--   * Certificates / competitions / winners: writes become ADMIN-ONLY
--     (server-side is_shabdika_admin gate, no longer just in-app).
--   * Certificate METADATA (table rows) readable only for:
--       admin  |  approved + public  |  linked winner (own private cert)
--     — implements PRD §18 "unpublished/private certificates are
--       inaccessible without permission" at the metadata level too.
--   * Storage objects in the private 'certificates' bucket are readable
--     only under the SAME predicate (admin | approved+public | linked
--     winner). Signed-URL preview (createSignedUrl), direct download and
--     admin management all keep working — they check this same policy.
--   * platform_settings / points_ledger / share_events /
--     certificate_downloads: direct client writes BLOCKED (all writes
--     were already RPC/trigger-only; the old blanket policies allowed
--     forged rows).
--   * award_points: execute revoked from authenticated/anon — it is an
--     internal ledger primitive; clients only ever call record_share()
--     and check_streak_bonus() (phase1 §2 design note). Prevents
--     self-crediting via direct RPC.
--
-- Read compatibility (verified against lib/services/rewards_service.dart):
--   browse competitions/winners (public read policies unchanged),
--   certificate preview via createSignedUrl (policy below),
--   downloadCertificateBytes (policy below),
--   My Certificates for the linked winner (owner clause below),
--   admin upload/update/delete (admin clauses below).
-- ============================================================================

set check_function_bodies = false;

-- ============================================================================
-- 1. CERTIFICATE DOMAIN TABLES: admin-only writes
-- ============================================================================

drop policy if exists "competitions_write" on public.competitions;
drop policy if exists "competitions_admin_write" on public.competitions;
create policy "competitions_admin_write" on public.competitions
  for all to authenticated
  using (public.is_shabdika_admin())
  with check (public.is_shabdika_admin());

drop policy if exists "competition_winners_write" on public.competition_winners;
drop policy if exists "competition_winners_admin_write" on public.competition_winners;
create policy "competition_winners_admin_write" on public.competition_winners
  for all to authenticated
  using (public.is_shabdika_admin())
  with check (public.is_shabdika_admin());

drop policy if exists "certificates_write" on public.certificates;
drop policy if exists "certificates_admin_write" on public.certificates;
create policy "certificates_admin_write" on public.certificates
  for all to authenticated
  using (public.is_shabdika_admin())
  with check (public.is_shabdika_admin());

-- ============================================================================
-- 2. CERTIFICATE METADATA: visibility-aware read
--    (admin | approved+public | linked winner). Public browse keeps seeing
--    approved public certificates; private/unapproved rows stop leaking.
-- ============================================================================

drop policy if exists "certificates_read" on public.certificates;
create policy "certificates_read" on public.certificates
  for select using (
    public.is_shabdika_admin()
    or (
      approval_state = 'approved'
      and (
        visibility = 'public'
        or exists (
          select 1 from public.competition_winners w
          where w.id = certificates.winner_id
            and w.user_uid = auth.uid()::text
        )
      )
    )
  );

-- ============================================================================
-- 3. LEDGER / SETTINGS / LOG TABLES: no direct client writes
--    (rows are written exclusively by SECURITY DEFINER RPCs + triggers;
--     the blanket Phase-1 write policies allowed forged inserts.)
-- ============================================================================

drop policy if exists "platform_settings_write" on public.platform_settings;
drop policy if exists "points_ledger_write" on public.points_ledger;
drop policy if exists "share_events_write" on public.share_events;
drop policy if exists "certificate_downloads_write" on public.certificate_downloads;
-- monthly_awards: Phase 3 reused the blanket name for its admin-only policy —
-- replace it here with a consistently-named admin write policy (same effect):
drop policy if exists "monthly_awards_write" on public.monthly_awards;
drop policy if exists "monthly_awards_admin_write" on public.monthly_awards;
create policy "monthly_awards_admin_write" on public.monthly_awards
  for all to authenticated
  using (public.is_shabdika_admin())
  with check (public.is_shabdika_admin());

-- ============================================================================
-- 4. CERTIFICATE STORAGE BUCKET: same predicate as the metadata table
-- ============================================================================

drop policy if exists "certificates_read_all" on storage.objects;
create policy "certificates_read_all" on storage.objects
  for select using (
    bucket_id = 'certificates'
    and (
      public.is_shabdika_admin()
      or exists (
        select 1
        from public.certificates c
        join public.competition_winners w on w.id = c.winner_id
        where c.storage_path = storage.objects.name
          and c.approval_state = 'approved'
          and (
            c.visibility = 'public'
            or (w.user_uid is not null and w.user_uid = auth.uid()::text)
          )
      )
    )
  );

drop policy if exists "certificates_admin_upload" on storage.objects;
create policy "certificates_admin_upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'certificates' and public.is_shabdika_admin());

drop policy if exists "certificates_admin_update" on storage.objects;
create policy "certificates_admin_update" on storage.objects
  for update to authenticated
  using (bucket_id = 'certificates' and public.is_shabdika_admin());

drop policy if exists "certificates_admin_delete" on storage.objects;
create policy "certificates_admin_delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'certificates' and public.is_shabdika_admin());

-- ============================================================================
-- 5. award_points: internal ledger primitive — no direct client execution
--    (clients call record_share() / check_streak_bonus() only, per design;
--     trigger + SECURITY DEFINER callers run as the function owner and are
--     unaffected by execute revokes.)
-- ============================================================================

revoke execute on function public.award_points(text, text, int, text, text)
  from authenticated, anon;

-- ============================================================================
-- DONE — PRD §3.2 (fraud safeguards), §14 (role-gated admin), §18
-- ("unpublished/private certificates are inaccessible without permission")
-- now hold at the DATABASE level, not just in the app.
-- ============================================================================

notify pgrst, 'reload schema';
