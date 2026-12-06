# iOS Fix — Push Notifications + Microphone Permission (v1.2.3+27)

## Problem 1 — Push notifications not arriving on iOS (TestFlight)

### Root causes (all fixed)

1. **`ios/Runner/Runner.entitlements` had NO `aps-environment` key.**
   Without it, the app binary has no APNs entitlement, so the device never
   gets an APNs token and FCM (which delivers over APNs on iOS) can never
   deliver anything. **FIX:** added `aps-environment = production`.

2. **The App ID / provisioning profile did not include Push Notifications.**
   Even with the entitlement in the file, the App Store provisioning profile
   must be minted AFTER the "Push Notifications" capability is enabled on
   the App ID. Old profiles never gain new capabilities, and Codemagic's
   `fetch-signing-files` silently reuses the old profile. **FIX:** a new
   Codemagic step ("Enable Push Notifications capability + refresh
   profiles") now:
   - enables `Push Notifications` + `Sign In with Apple` on `com.shabdika.app`
     via the App Store Connect API (idempotent, uses the existing
     integration key), and
   - deletes stale App Store profiles so a fresh one (with
     `aps-environment=production`) is created every build.

3. **Foreground notifications never rendered on iOS.**
   `NotificationService.showLocalNotification()` passed only
   `AndroidNotificationDetails`. On iOS, `flutter_local_notifications`
   shows nothing when the Darwin details are `null`. **FIX:** added
   `DarwinNotificationDetails` (banner, alert, sound, badge).

### MANUAL STEP — REQUIRED (cannot be done from the repo)

**Upload the APNs Auth Key to Firebase Console** (one time):

1. Apple Developer → Certificates, Identifiers & Profiles → Keys →
   create an **Apple Push Notifications service (APNs) Auth Key** (`.p8`),
   download it, note the **Key ID** and **Team ID**.
2. Firebase Console → Project Settings → **Cloud Messaging** →
   Apple app configuration → **APNs Authentication Key** → upload the
   `.p8`, enter Key ID + Team ID.

Shabdika values (2026-11-12):

- APNs key file: `AuthKey_93737U9PWQ.p8`
- Key ID: `93737U9PWQ`
- Team ID: `6TCG2W745L`
- Upload the SAME .p8 to BOTH rows (development AND production).
  TestFlight/App Store builds use the PRODUCTION APNs environment.

NOTE: the .p8 file itself is a secret — never commit it to the repo.

Without this, Firebase cannot forward messages to APNs and iOS push will
stay silent even with everything above fixed. (Android was never affected.)

## Problem 2 — "Microphone permission is needed" although Settings shows it ON

### Root cause

The app uses `permission_handler`. On iOS, that plugin compiles each
permission handler ONLY when its macro (e.g. `PERMISSION_MICROPHONE=1`) is
set in the **Podfile**. The Podfile had NO macros, so on iOS:

- `Permission.microphone.request()` → instantly returned
  `permanentlyDenied`, **regardless of the real system state**, and every
  voice message / call / live room showed "permission needed" even though
  Settings displayed it as enabled.

### Fix

1. `ios/Podfile` — added `GCC_PREPROCESSOR_DEFINITIONS` with
   `PERMISSION_MICROPHONE=1` (+ speech, camera, photos, media library,
   location, bluetooth) in `post_install`.
2. New `lib/utils/mic_permission.dart` — single iOS-safe gate
   (`ensureMicPermission`) used by:
   - DM voice messages (`dm_chat_screen.dart`)
   - Room voice messages (`room_chat_screen.dart`)
   - 1:1 voice calls (`voice_call_screen.dart`, `dm_chat_screen.dart`)
   - Live rooms (`live_room_screen.dart`)

   It treats `.limited` as granted and, when denied, shows a snackbar with
   an **Open Settings** deep link.

## What to do now

1. Do the Firebase APNs key upload (above) — REQUIRED for push.
2. Start the `ios-release` workflow in Codemagic.
3. Install the new build from TestFlight (v1.2.3 (27)).
4. First launch: allow notifications + microphone when prompted (or the
   app will offer "Open Settings").
