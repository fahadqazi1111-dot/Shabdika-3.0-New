# Shabdika 2.0 — Phase 4: Voice Calls (Deployment + Admin Guide)

**Scope:** PRD §10 — 1:1 voice calls between mutual followers (audio only).
**Status:** ✅ SQL ALREADY DEPLOYED to your live Supabase project (`bgfkcspiofokvgkriptv`) on the same day as Phase 3 — no SQL Editor step needed unless you rebuild from scratch.

---

## 1) SQL (only if setting up a fresh Supabase project)

Run in **Supabase Dashboard → SQL Editor**:

```
supabase/migrations/20261027000003_shabdika_20_phase4_voice_calls.sql
```

It creates:
- `voice_call_settings` — singleton config row (id = 1)
- `voice_calls` — one row per call attempt (RLS: participants can SELECT; all writes via RPC)
- 7 SECURITY DEFINER RPCs:
  `get_voice_call_limits()` · `start_voice_call(text)` · `answer_voice_call(uuid)` ·
  `end_voice_call(uuid, text)` · `get_voice_call(uuid)` · `get_active_voice_call()` ·
  `admin_update_voice_call_settings(int, int, boolean)`
- Realtime publication entry for `voice_calls` (signaling via postgres_changes)

## 2) What was added (client side)

| File | Purpose |
|---|---|
| `lib/services/voice_call_service.dart` | RPC calls + `VoiceCallModel` + realtime subscription helper |
| `lib/screens/call/voice_call_screen.dart` | Full call UI: ringing → connected → ended, mute/speaker/end, quota ring |
| `pubspec.yaml` | + `zego_express_engine: ^3.23.0` (already locked — no new native code) |
| `lib/screens/chat/dm_chat_screen.dart` | 📞 call button in the DM app bar (mutual-follow + block guarded) |
| `lib/screens/main/notifications_screen.dart` | 'call' notification rendering + tap-to-rejoin |
| `lib/services/notification_service.dart` | Foreground heads-up for incoming calls + tap routing |

## 3) How it works (zero-knowledge summary)

1. User taps 📞 in a DM → app checks both of you follow each other and nobody is blocked/on a call.
2. Other phone gets an **in-app ring + push notification** (existing FCM pipeline).
3. Accept → both phones connect via **ZegoCloud** (the same service already used for Live Rooms — no new account, no new keys).
4. Call auto-ends at the quota (default **5 minutes**) with a visible countdown ring.

## 4) Admin controls (run in Supabase SQL Editor when needed)

Turn ALL calls off (kill-switch — takes effect on the next call attempt):
```sql
select public.admin_update_voice_call_settings(p_enabled := false);
```
Turn back on:
```sql
select public.admin_update_voice_call_settings(p_enabled := true);
```
Change the call length (seconds — example: 15 minutes for everyone):
```sql
select public.admin_update_voice_call_settings(p_free_seconds := 900);
```
Read current settings:
```sql
select * from public.voice_call_settings;
```
(These admin RPCs must be called while signed in as your platform-admin account — e.g. via the app's Supabase session. Direct `update` on the table is blocked by RLS.)

`premium_call_seconds` (default 900 = 15 min) is **reserved** — the free/premium split will be wired in when the billing decision (PRD §10) is made.

## 5) Test script (2 devices, both signed in, mutual followers)

1. A opens DM with B → taps 📞 → B's phone rings (in-app + push).
2. B accepts → connected → timer + quota ring run; mute/speaker toggles work.
3. B hangs up → A sees "Call ended". A calls again → B declines → A sees "Call declined".
4. A calls and does nothing → after 45s the call auto-marks "No response".
5. While A is on a call, C calls A → C sees "busy" error.
6. Non-followers / blocked pairs: call button shows a friendly error.

## 6) Known limitations (documented, acceptable for v2.0)

- Ring timeout / quota enforcement is **client-driven** (a force-quit app ends the row server-side only when the peer detects stream loss — self-heal included).
- A live room and a voice call cannot run at the same time (single Zego engine per app session).
- Tapping an incoming-call push after the call already finished shows a friendly "purani call" message (by design).
