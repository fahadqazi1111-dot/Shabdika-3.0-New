-- ═══════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — Podcast hotfix 2026-12-15b: live_sessions.thumb_url
--
-- live_recording_complete() writes thumb_url on the final save, but the
-- column was missing on the live database — every recording would have
-- crashed at the very last step ('column "thumb_url" does not exist')
-- even after the chunk-upload fix. Found by the end-to-end RPC simulation
-- against the live DB; applied live immediately. Idempotent add so the
-- migration history matches production.
-- ═══════════════════════════════════════════════════════════════════════

alter table public.live_sessions add column if not exists thumb_url text;
