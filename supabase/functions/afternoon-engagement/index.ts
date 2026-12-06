// afternoon-engagement — daily cron at 3 PM IST (9:30 AM UTC).
// Sends a community engagement nudge to all active users.
// Schedule: "30 9 * * *"

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { getAccessToken, sendFcm } from "../_shared/fcm.ts";

const MESSAGES = [
  { title: "The community is buzzing! 🔥", body: "New posts are waiting for you — read, like, and comment!" },
  { title: "Someone needs your support 💬", body: "A kind comment can make someone's day. Open शब्दिका and spread the love." },
  { title: "Trending now on शब्दिका ✨", body: "See what writers are sharing today — you might find your new favorite." },
  { title: "Your followers miss you 👥", body: "Come back and connect — the शब्दिका family is waiting!" },
  { title: "5-minute reading break 📖", body: "Take a break and read something beautiful. Your community has been creating!" },
  { title: "Engage and grow! 🌱", body: "Comment on 3 posts today and earn the Active Commenter badge this week." },
  { title: "New voices, new stories ✍️", body: "Discover new writers on शब्दिका — you might find something that moves you." },
  { title: "Be the reason someone smiles 😊", body: "Drop a like or a thoughtful comment. Your words have power!" },
  { title: "Community spotlight! 🌟", body: "Amazing content is being shared right now. Open the app and explore!" },
  { title: "Connect with your tribe 🤝", body: "Writers support writers. Join the conversation on शब्दिका today." },
];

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

    const sb = createClient(supabaseUrl, serviceRoleKey, { auth: { persistSession: false } });
    const accessToken = await getAccessToken(JSON.parse(saJson));

    // Rotate message based on day of year
    const now = new Date();
    const dayOfYear = Math.floor((now.getTime() - new Date(now.getUTCFullYear(), 0, 0).getTime()) / 86400000);
    const msg = MESSAGES[dayOfYear % MESSAGES.length];

    const { data: users } = await sb
      .from("users")
      .select("uid, fcm_token")
      .not("fcm_token", "is", null)
      .neq("status", "permanently_deleted")
      .neq("status", "deactivated");

    let sent = 0;
    for (const user of users ?? []) {
      if (!user.fcm_token) continue;
      try {
        await sendFcm(
          user.fcm_token,
          msg.title,
          msg.body,
          { type: "motivation", targetId: "" },
          accessToken,
        );
        sent++;
      } catch (_) { /* skip bad tokens */ }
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
