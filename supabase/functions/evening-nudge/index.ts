// evening-nudge — daily cron at 7 PM IST (1:30 PM UTC).
// Sends an urgent posting reminder to users who haven't posted today.
// Schedule: "30 13 * * *"

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { getAccessToken, sendFcm } from "../_shared/fcm.ts";

const MESSAGES = [
  { title: "Still haven't posted today? ✍️", body: "A few hours left — share something and keep your streak alive!" },
  { title: "Your followers are waiting 👀", body: "You haven't posted yet today. Don't let the day pass without your words!" },
  { title: "Evening writing time! 🌙", body: "The evening is perfect for writing. Share a thought before midnight." },
  { title: "Don't miss today! ⏰", body: "Your streak is at stake — write something now, even just a few lines." },
  { title: "Last chance today! 🔥", body: "The शब्दिका community is waiting. Post something before the day ends!" },
  { title: "Write before you sleep 🌟", body: "A short post is better than no post. Share what's on your mind!" },
  { title: "Your voice is missing today 💬", body: "The community feels incomplete without your words. Post something now!" },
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

    const now = new Date();
    const pad = (n: number) => String(n).padStart(2, "0");
    const todayUtc = `${now.getUTCFullYear()}-${pad(now.getUTCMonth() + 1)}-${pad(now.getUTCDate())}`;

    // Users who haven't posted today
    const { data: users } = await sb
      .from("users")
      .select("uid, fcm_token, last_post_date")
      .not("fcm_token", "is", null)
      .neq("status", "permanently_deleted")
      .neq("status", "deactivated")
      .or(`last_post_date.is.null,last_post_date.neq.${todayUtc}`);

    const dayOfYear = Math.floor((now.getTime() - new Date(now.getUTCFullYear(), 0, 0).getTime()) / 86400000);
    const msg = MESSAGES[dayOfYear % MESSAGES.length];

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
