# Shabdika 2.0 — Phase 2: Community (Deployment Guide)

**Scope:** Public Chat Rooms + Direct Messages (DMs) + Block/Report safety tools.
**PRD:** SHB-PRD-2.0-2026, Phase 2 "Community".

---

## 1) Run the SQL migration FIRST (required)

Open **Supabase Dashboard → SQL Editor** and run:

```
supabase/migrations/20261026000001_shabdika_20_phase2_community.sql
```

(or `supabase db push` if you use the CLI.)

This creates:
- `chat_rooms`, `chat_room_members`, `chat_room_messages`
- `dm_conversations`, `dm_messages`
- `user_blocks`, `content_reports`
- 25+ SECURITY DEFINER RPCs (all authorization server-side)
- RLS policies + realtime publication entries for live chat

Until the migration runs, chat screens will show friendly errors — the rest of
the app is unaffected.

## 2) What was added (client side)

| File | Purpose |
|---|---|
| `lib/services/chat_service.dart` | Rooms / DM / block / report APIs + realtime streams |
| `lib/widgets/chat_bubble.dart` | Shared message bubble (+ read receipts in DMs) |
| `lib/widgets/report_sheet.dart` | Reusable "Report content" bottom sheet |
| `lib/screens/chat/chat_rooms_screen.dart` | Discover / My Rooms hub (entry via Community) |
| `lib/screens/chat/create_room_screen.dart` | Create public room (name ≤ 60, desc ≤ 300) |
| `lib/screens/chat/room_chat_screen.dart` | Room chat: history paging, realtime, members & moderation sheet |
| `lib/screens/chat/dm_list_screen.dart` | Messages inbox: Chats + Requests tabs, blocked-users manager |
| `lib/screens/chat/dm_chat_screen.dart` | 1:1 chat: accept/decline bar, read receipts, block/report |
| `lib/screens/community/community_screen.dart` | **Modified** — "Chat Rooms & Messages" entry card |
| `lib/screens/home_screen.dart` | **Modified** — Message button on other writers' profiles |

## 3) How the PRD rules are enforced

**Public rooms**
- Text + emoji only — there is no attachment UI and the server
  (`validate_chat_text`) strips control characters, caps length at 2000.
- Owner: appoint/remove admins, ban anyone, delete room.
- Admins: ban/unban members (admins only by owner's grace).
- Bans **stick** — banned members cannot re-join until unbanned.
- Owner cannot leave without deleting; max 5 rooms/day/creator (spam guard).

**DMs**
- Gate = mutual follow (server RPC `are_mutual_follows`) **+ acceptance**
  (`request_dm` → `pending` → receiver `accept_dm` → `active`).
- Requester can cancel a pending request; receiver can decline (can be
  re-requested later).
- Blocks suppress DMs in both directions (either side blocked ⇒ blocked).

**Safety**
- Report reasons: spam, abuse, harassment, sexual, violence, other.
- Targets: user / room / room_message / dm_message — deduped per reporter.
- Blocked-users manager lives in Messages → ⋮ → Blocked users.

**Realtime**
- `supabase_realtime` publication now carries `chat_room_messages`,
  `dm_messages`, `chat_rooms`, `dm_conversations`.
- RLS-aware: users only ever receive events for conversations they belong to.

## 4) Build

No new pubspec dependencies. Build as usual (Codemagic / local Flutter).
Phase 1 migration (`20261025000001_shabdika_20_phase1.sql`) must already be applied.

## 5) Deliberate decisions (flagged from PRD open items)

- Shares rule from the main spec: **3 unique shares ⇒ +1** (kept from Phase 1).
- Declined DM requests can be re-requested (fresh `pending` state).
- Room message history: cursor pagination, 50/page, server-capped at 100.
- Reports are recorded but admin **review queue UI** arrives with the
  Phase 2.5/3 admin dashboard work.
