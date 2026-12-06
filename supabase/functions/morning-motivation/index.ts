// morning-motivation — daily cron at 8 AM IST (2:30 AM UTC).
// Sends an uplifting morning message to all active users with FCM tokens.
// Schedule: "30 2 * * *"

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { getAccessToken, sendFcm } from "../_shared/fcm.ts";

const MESSAGES = [
  { title: "Good morning! ☀️", body: "A new day, a new story. What will you write today?" },
  { title: "Rise and write! ✍️", body: "The best time to share your words is right now." },
  { title: "Morning inspiration 🌟", body: "Your words have the power to move someone today." },
  { title: "Start strong! 💪", body: "Great writers write every day. Begin your day with शब्दिका." },
  { title: "Good morning, writer! 📝", body: "The शब्दिका community is waiting for your thoughts." },
  { title: "A beautiful morning ✨", body: "Express yourself — someone out there needs your words." },
  { title: "Wake up and write! 🖊️", body: "Your creativity is your gift. Share it with the world today." },
];

const DAY_MESSAGES: Record<number, { title: string; body: string }> = {
  0: { title: "Happy Sunday! ☀️", body: "A peaceful day calls for thoughtful writing. Reflect and share." },
  1: { title: "New week, new words! ✍️", body: "Start the week strong — post something that inspires." },
  2: { title: "Tuesday energy! 🌟", body: "Keep the momentum going. Your audience is waiting for you." },
  3: { title: "Midweek magic! ✨", body: "Halfway there! Your words can brighten someone's Wednesday." },
  4: { title: "Thursday vibes! 📝", body: "Write something meaningful — the weekend is almost here!" },
  5: { title: "Friday writing! 🎯", body: "End the week with beautiful words. Post something today!" },
  6: { title: "Weekend creativity! 💜", body: "Free time = writing time! What story will you tell today?" },
};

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

    // Pick message based on day of week (IST day)
    const now = new Date();
    const istOffset = 5.5 * 60 * 60 * 1000;
    const istDay = new Date(now.getTime() + istOffset).getUTCDay();
    const msg = DAY_MESSAGES[istDay] ?? MESSAGES[Math.floor(Math.random() * MESSAGES.length)];

    // All users with FCM tokens (active accounts)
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

    return new Response(JSON.stringify({ ok: true, sent, day: istDay }), {
      headers: { "Content-Type": "application/json" },
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    return new Response(JSON.stringify({ error: msg }), {
      status: 500, headers: { "Content-Type": "application/json" },
    });
  }
});
