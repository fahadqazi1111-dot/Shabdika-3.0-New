-- Schedule 4 new daily notification cron jobs.
-- All times are UTC. The app's users are primarily in IST (UTC+5:30).
--
-- Schedule summary (IST → UTC):
--   morning-motivation   : 8:00 AM IST  → 2:30 AM UTC  → "30 2 * * *"
--   writing-prompt       : 11:00 AM IST → 5:30 AM UTC  → "30 5 * * *"
--   afternoon-engagement : 3:00 PM IST  → 9:30 AM UTC  → "30 9 * * *"
--   evening-nudge        : 7:00 PM IST  → 1:30 PM UTC  → "30 13 * * *"
--   streak-reminder      : already scheduled at "0 20 * * *"
--
-- NOTE: Deploy the 4 functions first with --no-verify-jwt flag:
--   supabase functions deploy morning-motivation --no-verify-jwt
--   supabase functions deploy writing-prompt --no-verify-jwt
--   supabase functions deploy afternoon-engagement --no-verify-jwt
--   supabase functions deploy evening-nudge --no-verify-jwt

SELECT cron.schedule(
  'morning-motivation-daily',
  '30 2 * * *',
  $$
  SELECT net.http_post(
    url := 'https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/morning-motivation',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{}'::jsonb
  ) AS request_id;
  $$
);

SELECT cron.schedule(
  'writing-prompt-daily',
  '30 5 * * *',
  $$
  SELECT net.http_post(
    url := 'https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/writing-prompt',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{}'::jsonb
  ) AS request_id;
  $$
);

SELECT cron.schedule(
  'afternoon-engagement-daily',
  '30 9 * * *',
  $$
  SELECT net.http_post(
    url := 'https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/afternoon-engagement',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{}'::jsonb
  ) AS request_id;
  $$
);

SELECT cron.schedule(
  'evening-nudge-daily',
  '30 13 * * *',
  $$
  SELECT net.http_post(
    url := 'https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/evening-nudge',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{}'::jsonb
  ) AS request_id;
  $$
);
