// streak-reminder — daily cron edge function.
// Schedule via Supabase Dashboard → Edge Functions → Schedule:
//   cron: "0 20 * * *"  (8 PM UTC daily)
//
// Queries users whose streak is AT RISK (posted yesterday, nothing today)
// and users whose streak JUST BROKE (last post was 2+ days ago, streak > 0),
// then sends a motivational FCM push to each via send-push-notification.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const PROJECT_ID = "shabkda-4a767";

function pemToDer(pem: string): ArrayBuffer {
  const base64 = pem
    .replace(/-----BEGIN PRIVATE KEY-----/, "")
    .replace(/-----END PRIVATE KEY-----/, "")
    .replace(/\s/g, "");
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes.buffer;
}

async function getAccessToken(sa: Record<string, string>): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = btoa(JSON.stringify({ alg: "RS256", typ: "JWT" }))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const payload = btoa(JSON.stringify({
    iss: sa.client_email, sub: sa.client_email,
    aud: "https://oauth2.googleapis.com/token",
    iat: now, exp: now + 3600,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
  })).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

  const signingInput = `${header}.${payload}`;
  const cryptoKey = await crypto.subtle.importKey(
    "pkcs8",
    pemToDer(sa.private_key.replace(/\\n/g, "\n")),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false, ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", cryptoKey,
    new TextEncoder().encode(signingInput),
  );
  const sigBase64 = btoa(String.fromCharCode(...new Uint8Array(signature)))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const jwt = `${signingInput}.${sigBase64}`;

  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: jwt,
    }),
  });
  const json = await res.json();
  if (!res.ok) throw new Error(`OAuth2 error: ${JSON.stringify(json)}`);
  return json.access_token as string;
}

async function sendFcm(
  token: string,
  title: string,
  body: string,
  data: Record<string, string>,
  accessToken: string,
): Promise<void> {
  await fetch(
    `https://fcm.googleapis.com/v1/projects/${PROJECT_ID}/messages:send`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${accessToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        message: {
          token,
          notification: { title, body },
          data,
          android: {
            priority: "high",
            notification: { channel_id: "shabdika_channel", sound: "default" },
          },
        },
      }),
    },
  );
}

Deno.serve(async (_req: Request) => {
  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const saJson = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
    if (!saJson) {
      return new Response(JSON.stringify({ error: "FIREBASE_SERVICE_ACCOUNT_JSON not set" }), {
        status: 500, headers: { "Content-Type": "application/json" },
      });
    }

    // Service-role client bypasses RLS — safe for scheduled server-side jobs.
    const sb = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false },
    });

    const accessToken = await getAccessToken(JSON.parse(saJson));

    const now = new Date();
    const pad = (n: number) => String(n).padStart(2, "0");
    const fmt = (d: Date) =>
      `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())}`;

    const todayDate = fmt(now);
    const yesterdayDate = fmt(new Date(now.getTime() - 86_400_000));
    const twoDaysAgo = fmt(new Date(now.getTime() - 2 * 86_400_000));

    // ── Users whose streak is AT RISK (posted yesterday, nothing yet today) ──
    const { data: atRisk } = await sb
      .from("users")
      .select("uid, display_name, streak_days, fcm_token")
      .eq("last_post_date", yesterdayDate)
      .gt("streak_days", 0)
      .not("fcm_token", "is", null);

    // ── Users whose streak JUST BROKE (last post ≤ 2 days ago, streak > 0) ──
    const { data: broken } = await sb
      .from("users")
      .select("uid, display_name, streak_days, fcm_token")
      .eq("last_post_date", twoDaysAgo)
      .gt("streak_days", 0)
      .not("fcm_token", "is", null);

    // Reset streak_days to 0 for broken-streak users.
    if (broken && broken.length > 0) {
      const brokenUids = broken.map((u: Record<string, unknown>) => u.uid as string);
      await sb.from("users").update({ streak_days: 0 }).in("uid", brokenUids);
    }

    let sent = 0;

    for (const user of atRisk ?? []) {
      const token = user.fcm_token as string;
      if (!token) continue;
      const days = user.streak_days as number;
      try {
        await sendFcm(
          token,
          `🔥 Don't break your ${days}-day streak!`,
          "Post something today to keep your writing streak alive.",
          { type: "streak_reminder", targetId: "streak" },
          accessToken,
        );

        // Insert in-app notification.
        await sb.from("notifications").insert({
          recipient_uid: user.uid,
          sender_uid: user.uid,
          sender_name: "शब्दिका",
          type: "streak_milestone",
          target_id: `streak_reminder_${todayDate}`,
          content: `${days}`,
          is_read: false,
          created_at: new Date().toISOString(),
        });

        sent++;
      } catch (_) { /* silently skip failed tokens */ }
    }

    for (const user of broken ?? []) {
      const token = user.fcm_token as string;
      if (!token) continue;
      try {
        await sendFcm(
          token,
          "Your streak ended — start fresh today!",
          "Every great writer has setbacks. Post today and start a new streak. 💪",
          { type: "streak_reminder", targetId: "streak" },
          accessToken,
        );
        sent++;
      } catch (_) { /* silently skip failed tokens */ }
    }

    return new Response(JSON.stringify({ ok: true, sent }), {
      headers: { "Content-Type": "application/json" },
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    return new Response(JSON.stringify({ error: msg }), {
      status: 500, headers: { "Content-Type": "application/json" },
    });
  }
});
