# Play Console: Foreground Service Permissions — Declaration Guide (v1.2.5 / versionCode 31)

Copy-paste ready answers for the Play Console error:

> **Error** — "You must let us know whether your app uses any Foreground Service permissions."

This error appears because the app manifest declares these Foreground Service (FGS)
permissions (required for background audio playback and voice calls):

| Manifest permission | Foreground service type | Feature |
|---|---|---|
| `FOREGROUND_SERVICE_MEDIA_PLAYBACK` | `mediaPlayback` | `AudioService` (audioservice plugin) — voice posts / audio keep playing when the app is minimised or the screen is off |
| `FOREGROUND_SERVICE_MICROPHONE` | `microphone` | `CallKeepAliveService` — keeps a 1:1 voice call alive when the user locks the screen mid-call |

The manifest is already compliant (each service has its `foregroundServiceType` set).
The only missing piece is the declaration **inside Play Console**.

---

## Step-by-step: where to declare

1. Open **Play Console** → select **Shabdika**.
2. Left menu: **Policy → App content** (or click the error banner — it links there).
3. Scroll to **Foreground service permissions** → click **Start declaration**.
4. Play lists every FGS permission found in your uploaded bundle
   (`FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `FOREGROUND_SERVICE_MICROPHONE`).
5. For **each** permission, complete the 3 questions below and **Save**.
6. Re-check **Policy → App content** — the error badge disappears within a few minutes.

Play asks for each permission:

1. **"Does your app use this permission?"** → Yes
2. **"Select all APK / app bundle versions that use it"** → select all available (includes 31)
3. **Video URL (YouTube)** + **description** of the core feature — paste from below.

---

## Paste-ready descriptions

### FOREGROUND_SERVICE_MEDIA_PLAYBACK

```
Shabdika is an Urdu and Hindi poetry and voice community app. Users listen to
audio posts — recorded poetry, voice notes and Reels. To let users continue
listening while multitasking or with the screen off, playback runs as a
mediaPlayback foreground service, which also shows standard media notification
controls (play / pause / stop). Playback starts only from a user action inside
the app, stops when the user stops it or closes the app, and never captures or
uploads any content. A screen recording of this behaviour is provided in the
video link.
```

### FOREGROUND_SERVICE_MICROPHONE

```
Shabdika offers 1:1 voice calls between community members. While a call is
active and the user locks the screen or switches apps, a microphone-type
foreground service keeps the call audio alive so the conversation continues —
the same behaviour as standard phone and calling apps. The microphone is active
only during an active call that the user initiated or accepted, runtime
permission is requested before any call, and nothing is recorded to files in
the background. A screen recording of an in-app voice call continuing with the
screen locked is provided in the video link.
```

---

## Video (required for most FGS types, always for microphone)

Record ONE short screen capture (a phone screen recording is fine), upload to
YouTube as **Unlisted**, and paste the link for both permissions:

1. (mediaPlayback) Open Shabdika → play a voice post or Reel → press Home and
   lock the screen → audio keeps playing → pull down the notification shade and
   show the media controls → press stop.
2. (microphone) Start a 1:1 voice call to a friend → talk → lock the screen
   mid-call → the call continues → unlock → hang up.

Keep the video public/unlisted (not private), no region limits, and stay
focused on the two behaviours above — reviewers reject private or unrelated videos.

---

## The deobfuscation warning — safe to ignore

> **Warning** — "There is no deobfuscation file associated with this App Bundle…"

This is **informational, not blocking**. In `android/app/build.gradle.kts` the
release build has `isMinifyEnabled = false` (R8/ProGuard is deliberately off
because it breaks the Zego and FFmpeg native SDKs in CI). With R8 off:

- no `mapping.txt` is produced (nothing exists to deobfuscate),
- Java/Kotlin stack traces in Play Console crashes stay fully readable,
- Dart stack traces are unaffected by R8 either way.

Nothing needs to be uploaded. If app size ever becomes a problem, R8 can be
enabled later together with the existing `proguard-rules.pro` and the resulting
`mapping.txt` uploaded under **App bundle explorer → version → Downloads** —
but that is a separate, risky change; do not do it for this release.
