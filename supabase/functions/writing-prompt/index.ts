// writing-prompt — daily cron at 11 AM IST (5:30 AM UTC).
// Sends a creative writing prompt to users who haven't posted today.
// Schedule: "30 5 * * *"

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { getAccessToken, sendFcm } from "../_shared/fcm.ts";

const PROMPTS = [
  { title: "Today's writing prompt ✍️", body: "What if you wrote about your happiest memory? Share it with शब्दिका!" },
  { title: "Spark your creativity 💡", body: "Describe a feeling you've never put into words before." },
  { title: "Today's challenge 🌸", body: "Write a short poem about the season you're in right now." },
  { title: "Share your wisdom 📖", body: "What's a life lesson you learned the hard way? Your story could inspire." },
  { title: "Paint with words 🌍", body: "Describe your favorite place using only the five senses." },
  { title: "Inspire someone today 💪", body: "Write about someone who inspired you recently. Tag them!" },
  { title: "Letter to yourself 📝", body: "What would you tell your younger self? Write it today." },
  { title: "Express yourself ✨", body: "Write about a moment that changed you forever." },
  { title: "Story time! 📚", body: "Begin a story with: 'It was the kind of day when everything felt different…'" },
  { title: "Poetic Sunday 🎵", body: "Try writing a ghazal or nazm today — even just two lines!" },
  { title: "Your voice matters 🎙️", body: "Share an opinion you've kept to yourself. The community wants to hear you!" },
  { title: "Write for 5 minutes ⏱️", body: "Set a timer for 5 minutes and just write. Don't stop. Your best work awaits!" },
  { title: "Daily reflection 🌙", body: "What made you smile today? Capture it in words before the day is over." },
  { title: "The world needs your words 🌐", body: "Write about something you wish more people understood." },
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

    // Users who haven't posted today and have FCM tokens
    const { data: users } = await sb
      .from("users")
      .select("uid, fcm_token, last_post_date")
      .not("fcm_token", "is", null)
      .neq("status", "permanently_deleted")
      .neq("status", "deactivated")
      .or(`last_post_date.is.null,last_post_date.neq.${todayUtc}`);

    // Rotate prompt based on day of year
    const dayOfYear = Math.floor((now.getTime() - new Date(now.getUTCFullYear(), 0, 0).getTime()) / 86400000);
    const prompt = PROMPTS[dayOfYear % PROMPTS.length];

    let sent = 0;
    for (const user of users ?? []) {
      if (!user.fcm_token) continue;
      try {
        await sendFcm(
          user.fcm_token,
          prompt.title,
          prompt.body,
          { type: "motivation", targetId: "" },
          accessToken,
        );
        sent++;
      } catch (_) { /* skip bad tokens */ }
    }

    return new Response(JSON.stringify({ ok: true, sent, prompt: prompt.title }), {
      headers: { "Content-Type": "application/json" },
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    return new Response(JSON.stringify({ error: msg }), {
      status: 500, headers: { "Content-Type": "application/json" },
    });
  }
});
