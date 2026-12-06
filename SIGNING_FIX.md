# Shabdika 2.0 — Play Console "signed with the wrong key" fix

## The error you saw

Google Play Console rejected the uploaded AAB (`app-release.aab`) with:

> Your Android App Bundle is signed with the wrong key.
> Expected SHA1: `96:64:B2:3F:85:5D:D6:61:D2:FF:50:C9:C1:A4:9C:26:FA:D4:E5:B6`
> Actual   SHA1: `3F:5F:7C:0A:45:93:37:4B:6A:D7:74:0A:73:FA:75:A3:E9:92:71:DB`

## Why it happened

Codemagic built the AAB signed with the **committed testing keystore**
(`android/app/shabdika-testing.keystore`, SHA-1
`3F:5F:7C:0A:45:93:37:4B:6A:D7:74:0A:73:FA:75:A3:E9:92:71:DB`).

But Google Play has a **different** key on record as your "upload key"
(SHA-1 `96:64:B2:3F:85:5D:D6:61:D2:FF:50:C9:C1:A4:9C:26:FA:D4:E5:B6`).
That original upload keystore is **not** in this repo (it was never
committed), so Codemagic can't sign with it.

Play Console only accepts uploads signed with the key it has on record.
→ Mismatch → rejection.

## How to verify which key a build used

The Gradle config now prints a diagnostic line during the build. Look
in the Codemagic build log for one of:

```
Shabdika signing: using EXTERNAL keystore from android/key.properties (storeFile=upload.keystore)
```
→ build used the original upload keystore (Path A is active). Play will accept it.

```
Shabdika signing: NO key.properties — falling back to committed TESTING keystore ...
```
→ build used the testing keystore. Play will **reject** it unless you did Path B.

---

## Fix — pick ONE of the two paths below

### PATH A — Use the original upload keystore (preferred if you still have it)

If you (or your previous developer) still have the `.jks`/`.keystore`
file whose SHA-1 is `96:64:B2:3F:85:5D:D6:61:D2:FF:50:C9:C1:A4:9C:26:FA:D4:E5:B6`,
plus its alias and passwords, do this once in Codemagic:

1. Open Codemagic → your **Shabdika** app → **App settings** →
   **Code signing**.
2. Under **Android keystore**, click **Manage** / **Add keystore**.
3. Upload the original keystore file and fill in:
   - Keystore password
   - Key alias
   - Key password
4. Save.

That's it. On the next `android-release` build:
- Codemagic injects `CM_KEYSTORE_PATH`, `CM_KEY_ALIAS`, `CM_KEY_PASSWORD`,
  `CM_KEYSTORE_PASSWORD`.
- The `Configure Android signing from Codemagic keystore (optional)`
  script in `codemagic.yaml` writes `android/key.properties`.
- `build.gradle.kts` reads it and signs the AAB with the uploaded keystore.
- The AAB's SHA-1 will be `96:64:B2:3F:...` → Play Console accepts it.

> The keystore never enters git. Codemagic stores it encrypted; only the
> build machine sees it via env vars.

### PATH B — Request an "upload key reset" in Play Console (if you lost the original keystore)

If the original keystore is gone, you cannot recreate it. Instead, ask
Google Play to reset your upload key to the committed testing keystore.
Free, takes ~1–2 business days.

**Step 1 — use the pre-generated PEM certificate (already in the repo):**

The file `android/app/shabdika-upload-key.pem` is already committed — it
is the public certificate of the testing keystore (SHA-1
`3F:5F:7C:0A:45:93:37:4B:6A:D7:74:0A:73:FA:75:A3:E9:92:71:DB`).
Use it directly as the file you send to Google — no need to generate
anything yourself.

If for some reason you need to regenerate it (e.g. the keystore changed):

```bash
keytool -export -rfc \
  -keystore android/app/shabdika-testing.keystore \
  -storepass android \
  -alias androiddebugkey \
  -file android/app/shabdika-upload-key.pem
```

The PEM contains only the **public** certificate — it is safe to send
by email or attach to a Play Console support request; it cannot be used
to sign anything.

**Step 2 — submit the reset request in Play Console:**

1. Open Google Play Console → **Shabdika** → **Setup** → **App integrity**
   (older UI: **Setup → App signing**).
2. Find the section about your **upload key certificate**.
3. Click **Request upload key reset**.
4. Provide a reason (e.g. "Lost the original upload keystore") and attach
   `shabdika-upload-key.pem`.
5. Submit.

**Step 3 — wait for Google's confirmation email** (~1–2 business days).
After they reset, the registered upload key becomes
`3F:5F:7C:0A:45:93:37:4B:6A:D7:74:0A:73:FA:75:A3:E9:92:71:DB`
(the testing keystore's SHA-1).

**Step 4 — rebuild and upload.** Trigger the Codemagic `android-release`
workflow again (no code change needed). The AAB will be signed with the
testing keystore, which now matches Play's record → accepted.

---

## After the fix — re-uploading

1. Trigger the **Shabdika Android Play Store (AAB + APK)** workflow in
   Codemagic.
2. Download the new `app-release.aab` from the build artifacts.
3. In Play Console → **Production** (or the track you use) → **Create
   release** → upload the AAB.
4. If you reused version `1.2.1+25` for the rejected attempt, bump it in
   `pubspec.yaml` (e.g. `version: 1.2.2+26`) before rebuilding, because
   Play may still hold the rejected version code as a draft.

## FAQ

**Q: Can I just delete the testing keystore from the repo?**
A: No — testing APK builds (the `android-apk` workflow) rely on it so
every direct-install test build shares the same SHA-1 registered in
Firebase for Google Sign-In. Keep it. It is only ever a *problem* for
Play Store AAB uploads, which Path A or Path B above resolves.

**Q: Does this affect already-installed users?**
A: No. App signing (Play's re-signing with the app signing key) is
separate from the upload key. A reset only changes which key is allowed
to *upload* new versions; installed apps keep updating normally.

**Q: I built the AAB locally, not on Codemagic. Same fix?**
A: Yes. For Path A locally, create `android/key.properties` next to
`android/app/`:
```
storeFile=<absolute or app-relative path to original keystore>
storePassword=<original store password>
keyAlias=<original key alias>
keyPassword=<original key password>
```
then `flutter build appbundle --release`. `android/key.properties` is
git-ignored, so it won't be committed.
