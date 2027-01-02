-- ============================================================================
-- Shabdika 3.0 — rev 28.2 (v3.0.0+50)
-- AUTH EMAIL RECOVERY FIX — password reset link + rate-limit relief
--
-- Problems fixed (live users on Play Store v1.1, server-side only):
--   1. Supabase recovery email had a link pointing to site_url =
--      http://localhost:3000 → dead end ("OTP arrives but no link").
--   2. 429 over_email_send_rate_limit on reset/setup-link calls: the app's
--      custom reset path (password_reset_codes upsert + verify_and_reset_password
--      RPC) was silently broken (RLS ON, no anon grants) so EVERY reset fell
--      back to resetPasswordForEmail and hit the 60s per-user window
--      (smtp_max_frequency) and the 30/hour project cap.
--
-- CONFIG APPLIED VIA DASHBOARD / MANAGEMENT API (not SQL — documented here):
--   site_url                       = https://shabdika.com
--   uri_allow_list                 = https://shabdika.com/**,
--                                    https://shabkda-4a767.web.app/**,
--                                    shabdika://**
--   mailer_templates_recovery_content = keeps {{ .Token }} for OTP-style reads
--                                    AND adds a "Set New Password" button →
--                                    {{ .SiteURL }}/reset-password?token_hash={{ .TokenHash }}&type=recovery
--                                    (the web page lives on Hostinger at
--                                    https://shabdika.com/reset-password —
--                                    source: deploy/hostinger/reset-password.html)
--   smtp_max_frequency             = 30  (per-user minimum interval, was 60)
--   rate_limit_email_sent          = 100 (per-hour project cap, was 30)
--   Custom SMTP (smtp.gmail.com:587, shabkda@gmail.com) was already active.
--
-- SECURITY NOTE — password_reset_codes STAYS LOCKED (no anon grants/policies):
--   an anon-writable (email, code) row would let anyone plant a self-chosen
--   code for ANY user's email and reset that account with two API calls
--   (insert-first takeover). The app generates the code client-side, so this
--   cannot be fixed server-side without a new app build. The secure reset
--   path is GoTrue's recovery link → token_hash web page (the app's fallback
--   flow reaches it automatically).
-- ============================================================================

-- 1. verify_and_reset_password — hardened (kept for the custom OTP flow):
--      • 15-minute code expiry (codes previously never expired)
--      • staff/admin accounts can never be reset through the code flow
--      • search_path pinned (security-definer hygiene)
--      • returns false when the auth account does not exist
create or replace function public.verify_and_reset_password(target_email text, target_code text, new_password text)
returns boolean
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_email text := btrim(target_email);
  v_updated int := 0;
begin
  -- Staff/admin accounts can never be reset through the code flow.
  if exists (
    select 1 from public.users u
    where lower(u.email) = lower(v_email)
      and (coalesce(u.is_admin, false) or lower(coalesce(u.role, '')) = 'admin')
  ) then
    return false;
  end if;

  -- Code must match, be fresh (15 min), and belong to a real auth account.
  if exists (
    select 1 from public.password_reset_codes
    where email = v_email and code = btrim(target_code)
      and created_at > now() - interval '15 minutes'
  ) then
    update auth.users
       set encrypted_password = crypt(new_password, gen_salt('bf'))
     where email = v_email or lower(email) = lower(v_email);
    get diagnostics v_updated = row_count;
    if v_updated = 0 then
      return false;
    end if;
    delete from public.password_reset_codes where email = v_email;
    return true;
  end if;
  return false;
end;
$function$;
