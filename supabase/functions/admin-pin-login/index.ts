// admin-pin-login — Shabdika 2.0 super admin PIN gate.
//
// Validates the platform PIN server-side and, on success, mints a REAL
// GoTrue session for the dedicated super admin account. The client then
// calls auth.setSession(refresh_token) so every admin RPC/RLS check runs
// with a genuine admin JWT (is_shabdika_admin() = true).
//
// Secrets (set via Management API):
//   SUPER_ADMIN_EMAIL     - dedicated super admin account email
//   SUPER_ADMIN_PASSWORD  - its password (never shipped in the app)
//   SUPER_ADMIN_PIN       - fallback PIN when admin_config has no row

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

// Naive per-IP rate limit (per edge instance).
const attempts = new Map<string, number[]>();

function json(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, 'Content-Type': 'application/json' },
  });
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405);

  const ip = req.headers.get('x-forwarded-for')?.split(',')[0]?.trim() ?? 'unknown';
  const now = Date.now();
  const window = (attempts.get(ip) ?? []).filter((t) => now - t < 60_000);
  if (window.length >= 8) {
    return json({ error: 'Too many attempts. Try again in a minute.' }, 429);
  }
  window.push(now);
  attempts.set(ip, window);

  try {
    const body = await req.json().catch(() => ({}));
    const pin = typeof body?.pin === 'string' ? body.pin.trim() : '';
    if (!pin) return json({ error: 'PIN required' }, 400);

    const url = Deno.env.get('SUPABASE_URL')!;
    const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;

    // 1) Validate the PIN server-side (service role bypasses RLS).
    //    admin_config row wins so dashboard PIN changes take effect
    //    immediately; secret + hardcoded fallback keep the gate working
    //    even if the row is deleted.
    const cfgRes = await fetch(
      `${url}/rest/v1/admin_config?select=value&key=eq.super_admin_pin&limit=1`,
      { headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}` } },
    );
    const cfgRows = cfgRes.ok ? await cfgRes.json() : [];
    const dbPin = Array.isArray(cfgRows) && cfgRows[0]?.value ? String(cfgRows[0].value) : null;
    const secretPin = Deno.env.get('SUPER_ADMIN_PIN') ?? null;
    const effectivePin =
      dbPin && dbPin.length > 0
        ? dbPin
        : secretPin && secretPin.length > 0
          ? secretPin
          : '786786';
    if (pin !== effectivePin) return json({ error: 'Incorrect PIN' }, 401);

    // 2) Mint a REAL GoTrue session for the dedicated super admin account.
    const email = Deno.env.get('SUPER_ADMIN_EMAIL');
    const password = Deno.env.get('SUPER_ADMIN_PASSWORD');
    if (!email || !password) {
      return json({ error: 'Super admin credentials not configured' }, 500);
    }

    const tokenRes = await fetch(`${url}/auth/v1/token?grant_type=password`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', apikey: serviceKey },
      body: JSON.stringify({
        email,
        password,
        gotrue_meta_security: { captcha_token: null },
      }),
    });
    if (!tokenRes.ok) {
      const detail = await tokenRes.text();
      return json({ error: 'Super admin sign-in failed', detail }, 500);
    }
    const session = await tokenRes.json();
    return json(
      {
        refresh_token: session.refresh_token,
        access_token: session.access_token,
        expires_in: session.expires_in,
        user_id: session.user?.id,
      },
      200,
    );
  } catch (e) {
    return json({ error: 'Unexpected error', detail: String(e) }, 500);
  }
});
