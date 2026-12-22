// Shabdika — youtube-callback edge function (rev 17)
//
// WHY THIS FUNCTION EXISTS (the OAuth redirect problem, solved for good):
//
//   The old consent flow redirected Google back to the custom app scheme
//   `shabdika://youtube-oauth`. Custom URI schemes are only accepted for
//   iOS/Android OAuth client types — a "Web application" client (the type
//   every guide, including ours, tells the admin to create) REJECTS custom
//   schemes at the consent page with redirect_uri_mismatch. Result: the
//   admin could never finish "Connect YouTube".
//
//   THE FIX — the function IS the redirect target:
//     consent → https://<project>.supabase.co/functions/v1/youtube-callback?code=…
//   • https redirect URIs are always accepted for Web application clients.
//   • The function exchanges the code server-side (Deno fetch) with the
//     Client ID/Secret stored in live_private_settings — the secret never
//     touches the app binary, and the access/refresh tokens never leave the
//     database. It then writes youtube_refresh_token / youtube_access_token
//     / youtube_connected through the SAME keys the existing SQL exchange
//     uses, so admin_youtube_status flips to connected and the admin panel's
//     3-second status poll picks it up with zero app-side changes.
//   • The legacy deep-link path (youtube_oauth_exchange SQL + app handler)
//     stays untouched for clients that do allow custom schemes.
//
// DEPLOY (one-time):
//   supabase functions deploy youtube-callback --no-verify-jwt
//   (--no-verify-jwt is REQUIRED: the redirecting browser carries no JWT.)
//   Then add this exact URL under "Authorized redirect URIs" of the OAuth
//   client in Google Console:
//     https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/youtube-callback
//
// verify_jwt = false (see deploy note above). CORS: browser-only GET from
// Google's redirect — no CORS headers needed, the page is a top-level
// navigation, not a fetch.

import { createClient } from "npm:@supabase/supabase-js@2";

const admin = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

const APP_LOGO =
  "https://bgfkcspiofokvgkriptv.supabase.co/storage/v1/object/public/post_media/branding/shabdika-og-logo.png";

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
  .card{max-width:420px;margin:24px;padding:36px 30px;text-align:center;border-radius:20px;
        background:#181b22;border:1px solid #2a2e38;box-shadow:0 18px 50px rgba(0,0,0,.45)}
  img.logo{width:76px;height:76px;border-radius:18px;margin-bottom:18px}
  h1{font-size:20px;margin:0 0 10px;color:${accent}}
  p{font-size:14px;line-height:1.6;margin:0 0 6px;color:#b9bfcc;word-break:break-word}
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

  // The token endpoint requires the redirect_uri to be BYTE-IDENTICAL to the
  // one used at consent — deriving it from this request guarantees that even
  // if the project domain changes.
  const redirectUri = url.origin + url.pathname;

  const errParam = url.searchParams.get("error");
  const code = url.searchParams.get("code");

  if (errParam) {
    return page(
      "YouTube not connected",
      `<p>Google returned: <b>${errParam}</b></p>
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
  let tokenRes: Response;
  try {
    tokenRes = await fetch("https://oauth2.googleapis.com/token", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        code,
        client_id: clientId,
        client_secret: clientSecret,
        redirect_uri: redirectUri,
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

  const token = (await tokenRes.json()) as Record<string, unknown>;

  if (!tokenRes.ok || token["error"]) {
    const desc =
      (token["error_description"] as string | undefined) ??
      (token["error"] as string | undefined) ??
      "unknown";
    return page(
      "YouTube connect failed",
      `<p>Google rejected the authorization: <b>${desc}</b></p>
       <p>Common causes: the consent page was opened twice, the code expired
       (codes live ~10 minutes), or the redirect URI was changed. Just press
       Connect YouTube again.</p>`,
      false,
    );
  }

  const refreshToken = token["refresh_token"] as string | undefined;
  const accessToken = token["access_token"] as string | undefined;

  if (!refreshToken) {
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

  return page(
    "YouTube connected",
    `<p>The channel is now linked to Shabdika.</p>
     <p>Every saved podcast recording will upload to YouTube
     automatically — the app shows its thumbnail with a
     <i>To Watch Full Podcast, Visit YouTube</i> button.</p>`,
    true,
  );
});
