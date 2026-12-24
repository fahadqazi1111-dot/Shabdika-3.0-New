// Shabdika — youtube-callback edge function (rev 17, hotfix A)
//
// WHY THIS FUNCTION EXISTS (the OAuth redirect problem, solved for good):
//
//   The old consent flow redirected Google back to the custom app scheme
//   `shabdika://youtube-oauth`. Custom URI schemes are only accepted for
//   iOS/Android OAuth client types — a "Web application" client REJECTS
//   custom schemes at the consent page with redirect_uri_mismatch. Result:
//   the admin could never finish "Connect YouTube".
//
//   THE FIX — the function IS the redirect target:
//     consent → https://<project>.supabase.co/functions/v1/youtube-callback?code=…
//   The function exchanges the code server-side (secret stays in the DB),
//   writes youtube_refresh_token / youtube_access_token / youtube_connected
//   through the SAME keys the SQL exchange uses, and the admin panel's
//   3-second status poll flips to "connected" with zero app-side changes.
//
// HOTFIX A (Dec 24) — invalid_grant at the token exchange:
//
//   Every exchange failed with Google's {"error":"invalid_grant",
//   "error_description":"Bad Request"} although the consent redirect itself
//   worked. Root cause: inside the Edge runtime `new URL(req.url)` does NOT
//   carry the public project host, so the redirect_uri we sent during the
//   exchange differed from the one used at consent — Google rejects exactly
//   that combination with invalid_grant (it does NOT burn the code).
//
//   Fix: derive the redirect_uri from the SUPABASE_URL env (which IS the
//   public project URL) first, with x-forwarded-* and req.url fallbacks, and
//   retry the exchange across candidates while the error is invalid_grant.
//   A ?debug=1 diagnostic page shows precisely what the runtime sees, and
//   the failure page now prints Google's real error, the description, and
//   the redirect_uri used — no more guessing.
//
// DEPLOY (one-time):
//   supabase functions deploy youtube-callback --no-verify-jwt
//   (--no-verify-jwt is REQUIRED: the redirecting browser carries no JWT.)
//   "Authorized redirect URIs" of the OAuth client in Google Console must
//   contain: https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/youtube-callback

import { createClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = (Deno.env.get("SUPABASE_URL") ?? "").replace(/\/$/, "");
const admin = createClient(
  SUPABASE_URL,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

const APP_LOGO =
  "https://bgfkcspiofokvgkriptv.supabase.co/storage/v1/object/public/post_media/branding/shabdika-og-logo.png";

const PATH = "/functions/v1/youtube-callback";
const TOKEN_URL = "https://oauth2.googleapis.com/token";

function esc(s: string): string {
  return s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function page(title: string, body: string, ok: boolean): Response {
  const accent = ok ? "#1f8a4c" : "#c0392b";
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${title} — Shabdika</title>
<style>
  body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;
       background:#0f1115;font-family:-apple-system,'Segoe UI',Roboto,sans-serif;color:#eee}
  .card{max-width:440px;margin:24px;padding:36px 30px;text-align:center;border-radius:20px;
        background:#181b22;border:1px solid #2a2e38;box-shadow:0 18px 50px rgba(0,0,0,.45)}
  img.logo{width:76px;height:76px;border-radius:18px;margin-bottom:18px}
  h1{font-size:20px;margin:0 0 10px;color:${accent}}
  p{font-size:14px;line-height:1.6;margin:0 0 6px;color:#b9bfcc;word-break:break-word}
  code{font-size:12px;color:#8fd0ff;word-break:break-all}
  .hint{font-size:12px;color:#7a8194;margin-top:18px}
</style>
</head>
<body><div class="card">
<img class="logo" src="${APP_LOGO}" alt="Shabdika">
<h1>${title}</h1>
${body}
<p class="hint">You can close this page and return to the Shabdika app.</p>
</div></body></html>`;
  return new Response(html, {
    status: ok ? 200 : 400,
    headers: { "content-type": "text/html; charset=utf-8" },
  });
}

Deno.serve(async (req: Request) => {
  const url = new URL(req.url);

  // ── DIAGNOSTIC PAGE (?debug=1) ────────────────────────────────────────────
  // Shows exactly which host/headers the runtime sees — settles any
  // redirect_uri derivation question in one visit. Safe: leaks no secrets.
  if (url.searchParams.has("debug")) {
    const fwd = [...req.headers.entries()]
      .filter(([k]) => k.startsWith("x-forwarded") || k === "host");
    const rows = fwd
      .map(([k, v]) => `<tr><td><b>${esc(k)}</b></td><td>${esc(v)}</td></tr>`)
      .join("");
    const derived = SUPABASE_URL ? `${SUPABASE_URL}${PATH}` : "(SUPABASE_URL unset)";
    return new Response(
      `<!doctype html><html><head><meta charset="utf-8">
<title>youtube-callback diagnostics</title></head>
<body style="font-family:ui-monospace,monospace;background:#111;color:#ddd;padding:24px;font-size:13px">
<h3 style="color:#8fd0ff">youtube-callback diagnostics</h3>
<p>req.url            = ${esc(req.url)}</p>
<p>url.origin         = ${esc(url.origin)}</p>
<p>url.pathname       = ${esc(url.pathname)}</p>
<p>SUPABASE_URL env   = ${esc(Deno.env.get("SUPABASE_URL") ?? "(unset)")}</p>
<p>redirect_uri used  = ${esc(derived)}</p>
<table border="1" cellpadding="6" style="border-collapse:collapse;margin-top:12px">
<tr><th colspan="2" style="color:#8fd0ff">forwarded headers</th></tr>${rows}
</table>
</body></html>`,
      { headers: { "content-type": "text/html; charset=utf-8" } },
    );
  }

  // ── redirect_uri candidates, best first ──────────────────────────────────
  // 1. SUPABASE_URL env — the public project URL, byte-identical to what the
  //    consent request used (that is the whole hotfix).
  // 2. x-forwarded-proto / x-forwarded-host — gateway-forwarded public host.
  // 3. req.url origin — last resort (may be an internal runtime address).
  const candidates: string[] = [];
  const add = (u: string) => {
    if (u && !candidates.includes(u)) candidates.push(u);
  };
  add(`${SUPABASE_URL}${PATH}`);
  const fwdHost = req.headers.get("x-forwarded-host");
  const fwdProto = req.headers.get("x-forwarded-proto") ?? "https";
  if (fwdHost) add(`${fwdProto}://${fwdHost}${url.pathname}`);
  add(url.origin + url.pathname);

  const errParam = url.searchParams.get("error");
  const code = url.searchParams.get("code");

  if (errParam) {
    return page(
      "YouTube not connected",
      `<p>Google returned: <b>${esc(errParam)}</b></p>
       <p>If you pressed "Cancel" or denied access, start again from
       Admin &gt; Live Management &gt; YouTube.</p>`,
      false,
    );
  }
  if (!code) {
    return page(
      "Missing authorization code",
      "<p>No <b>code</b> parameter was present in the redirect. Start the connection again from the Shabdika admin panel.</p>",
      false,
    );
  }

  // Stored credentials (saved by the admin via admin_youtube_connect).
  let clientId = "";
  let clientSecret = "";
  try {
    const cid = await admin.rpc("live_private_get", { p_key: "youtube_client_id" });
    const csec = await admin.rpc("live_private_get", { p_key: "youtube_client_secret" });
    clientId = (cid.data as string | null) ?? "";
    clientSecret = (csec.data as string | null) ?? "";
  } catch (_e) {
    return page(
      "Storage error",
      "<p>Could not read the saved YouTube credentials. Open the admin panel, re-save the credentials and try again.</p>",
      false,
    );
  }
  if (!clientId || !clientSecret) {
    return page(
      "Credentials missing",
      "<p>Save the YouTube Client ID and Client Secret in Admin &gt; Live Management &gt; YouTube first, then press Connect again.</p>",
      false,
    );
  }

  // Server-side code exchange — the secret stays here, inside the function.
  // A redirect_uri mismatch surfaces as invalid_grant WITHOUT burning the
  // code, so retrying the next candidate is safe. Any other error stops.
  let token: Record<string, unknown> | null = null;
  let usedRedirect = "";
  let lastError = "";
  let lastDesc = "";
  for (const cand of candidates) {
    let res: Response;
    try {
      res = await fetch(TOKEN_URL, {
        method: "POST",
        headers: { "content-type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          code,
          client_id: clientId,
          client_secret: clientSecret,
          redirect_uri: cand,
          grant_type: "authorization_code",
        }).toString(),
      });
    } catch (_e) {
      return page(
        "Network error",
        "<p>Could not reach Google's token endpoint. Check connectivity and try connecting again.</p>",
        false,
      );
    }
    const body = (await res.json().catch(() => ({}))) as Record<string, unknown>;
    usedRedirect = cand;
    lastError = (body["error"] as string | undefined) ?? (res.ok ? "" : `HTTP ${res.status}`);
    lastDesc = (body["error_description"] as string | undefined) ?? "";
    if (res.ok && !body["error"]) {
      token = body;
      break;
    }
    if (lastError !== "invalid_grant") break; // mismatched redirect → try next candidate
  }

  if (!token) {
    // Persist the failure for remote diagnostics, then show it plainly.
    try {
      await admin.rpc("live_private_set", {
        p_key: "youtube_last_connect_error",
        p_value: JSON.stringify({
          at: new Date().toISOString(),
          error: lastError,
          description: lastDesc,
          redirect_tried: usedRedirect,
          candidates,
        }),
      });
    } catch (_e) { /* diagnostics are best-effort */ }
    const detail = [
      lastError ? `Google said: <b>${esc(lastError)}</b>` : "",
      lastDesc ? `(${esc(lastDesc)})` : "",
    ].filter(Boolean).join(" ");
    return page(
      "YouTube connect failed",
      `<p>${detail || "The authorization could not be completed."}</p>
       <p>redirect_uri tried: <code>${esc(usedRedirect || "(none)")}</code></p>
       <p>Common causes: the consent page was opened twice, the code expired
       (codes live ~10 minutes), or the redirect URI was changed. Just press
       Connect YouTube again.</p>`,
      false,
    );
  }

  const refreshToken = token["refresh_token"] as string | undefined;
  const accessToken = token["access_token"] as string | undefined;

  if (!refreshToken) {
    try {
      await admin.rpc("live_private_set", {
        p_key: "youtube_last_connect_error",
        p_value: JSON.stringify({
          at: new Date().toISOString(),
          error: "no_refresh_token",
          redirect_tried: usedRedirect,
        }),
      });
    } catch (_e) { /* diagnostics are best-effort */ }
    return page(
      "No refresh token",
      `<p>Google returned an access token but no refresh token. Sign out of
       Google in this browser, then press Connect YouTube again — the
       consent screen will re-appear with the approval checkbox.</p>`,
      false,
    );
  }

  // Store with the SAME keys the SQL exchange path uses — everything
  // downstream (admin_youtube_status, youtube_token_request, the
  // recording pipeline's upload gate) keeps working unchanged.
  await admin.rpc("live_private_set", { p_key: "youtube_refresh_token", p_value: refreshToken });
  if (accessToken) {
    await admin.rpc("live_private_set", { p_key: "youtube_access_token", p_value: accessToken });
  }
  await admin.rpc("live_private_set", { p_key: "youtube_connected", p_value: "true" });
  await admin.rpc("live_private_set", { p_key: "youtube_last_connect_error", p_value: null });

  return page(
    "YouTube connected",
    `<p>The channel is now linked to Shabdika.</p>
     <p>Every saved podcast recording will upload to YouTube
     automatically — the app shows its thumbnail with a
     <i>To Watch Full Podcast, Visit YouTube</i> button.</p>`,
    true,
  );
});
