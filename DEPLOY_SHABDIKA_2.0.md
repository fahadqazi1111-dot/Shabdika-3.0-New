# Shabdika 2.0 — Complete Updated App (Phase 1 + Phase 2)

**Version:** v1.1.0+23 → Shabdika 2.0 build
**PRD:** SHB-PRD-2.0-2026
**Status:** All code complete & verified. SQL migrations must be run in Supabase before deploying.

This zip contains the FULL Flutter app with all Shabdika 2.0 changes already merged:

## ✅ What's inside (Phase 1 — Core & Trust)
| Feature | Files |
|---|---|
| Infinite scroll feed (cursor/offset pagination) | `lib/screens/main/home_feed_screen.dart`, `lib/services/supabase_service.dart` |
| Server-side points: post +5, like +2, comment +3, 3-shares +1, 30-day streak +100, first post +10, profile complete +10 | `supabase/migrations/20261025000001_shabdika_20_phase1.sql` |
| Team Shabdika auto welcome comment (first post, once only) | same migration |
| Rewards dashboard (points, streak, leaderboard, history) | `lib/screens/rewards/rewards_dashboard_screen.dart` |
| Competitions + winners + certificates (view/download/share) | `lib/screens/rewards/competitions_tab.dart` |
| Admin: create competitions, add winners, upload certificates, publish | `lib/screens/admin/competitions_admin_page.dart` |
| Profile grids paginated + Rewards entry pill | `lib/screens/home_screen.dart` |
| Community "Rewards & Certificates" card | `lib/screens/community/community_screen.dart` |
| New notification types (points/certificate/leaderboard) | `lib/screens/main/notifications_screen.dart` |

## ✅ What's inside (Phase 2 — Community)
| Feature | Files |
|---|---|
| Public chat rooms (text+emoji, owner/admin moderation, bans stick, delete room) | `lib/screens/chat/*`, `lib/services/chat_service.dart` |
| DMs (mutual-follow gate + accept/decline requests, read receipts) | `lib/screens/chat/dm_*.dart` |
| Block user + report content (6 reasons) | `lib/widgets/report_sheet.dart`, `lib/widgets/chat_bubble.dart` |
| Profile "Message" button (following users) | `lib/screens/home_screen.dart` |
| Community "Chat Rooms & Messages" card | `lib/screens/community/community_screen.dart` |

Full Phase 2 details: see `DEPLOY_PHASE2.md`.

---

## 🚀 DEPLOY STEPS (in this exact order)

### Step 1 — Run Phase 1 SQL (REQUIRED FIRST)
Supabase Dashboard → SQL Editor → paste & run:
```
supabase/migrations/20261025000001_shabdika_20_phase1.sql
```
Creates: points_ledger, share_events, platform_settings, competitions,
competition_winners, certificates, certificate_downloads, monthly_awards,
private storage bucket `certificates`, points triggers, leaderboard RPCs.

### Step 2 — Run Phase 2 SQL (REQUIRED SECOND)
Supabase Dashboard → SQL Editor → paste & run:
```
supabase/migrations/20261026000001_shabdika_20_phase2_community.sql
```
Creates: chat_rooms, chat_room_members, chat_room_messages,
dm_conversations, dm_messages, user_blocks, content_reports,
30+ SECURITY DEFINER RPCs, realtime publication entries.

### Step 3 — Build & ship the app
Build via Codemagic or local Flutter as usual (`codemagic.yaml` included).
No new pubspec dependencies were added — `pubspec.yaml` is unchanged.

---

## 🔒 How rules are enforced (server-side, clients cannot forge)
- Points are awarded/reversed by SECURITY DEFINER triggers on the server.
- Idempotent: unique index on (user, event, target) — no double awards.
- Chat/DM authorization (membership, bans, mutual-follow, blocks) is
  enforced inside RPCs, never trusted from the client.
- Certificates download goes through `get_certificate_download_url`
  (authorization + audit trail in certificate_downloads).

## 📝 PRD decisions applied (provisional — confirm with team)
- Shares: every 3 unique shares ⇒ +1 (PRD had conflicting wording).
- 30-day streak bonus repeats every completed cycle.
- Leaderboard month boundaries use UTC.
- 18+ content: NOT implemented (concept stage, not approved).
- Voice calls & Live enhancements: NOT in this build (Phase 4 scope).

## ⚠️ Known pre-existing notes (not regressions)
- `get_top_users`, `send_admin_notification`, `sync_admin_status_for_email`
  RPCs are called by original app code but defined only in your live
  Supabase project (not in repo SQL). Unchanged from original app.
