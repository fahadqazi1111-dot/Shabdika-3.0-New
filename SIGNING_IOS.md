# Shabdika iOS — Codemagic Code Signing Setup

## The 409 "already have a current Distribution certificate" error

### What's happening

Codemagic's `fetch-signing-files` step uses `--certificate-key` (a
private key) to **match** against existing Distribution certs in your
Apple Developer account. If a cert was created with the SAME private
key, it gets reused. Otherwise Codemagic tries to create a NEW cert
with `--create`.

The default `codemagic.yaml` snippet runs:

```bash
openssl genrsa -out /tmp/cert_key.pem 2048
```

This generates a **brand-new private key on every single build**.
Result:

1. Build #1 → new key, no existing cert matches → `--create` makes a
   new Distribution cert. Build succeeds.
2. Build #2 → ANOTHER new key, the cert from Build #1 doesn't match
   (different key) → `--create` tries to make yet another cert →
   Apple's 2-cert-per-team limit is full (1 old + 1 from Build #1)
   → **HTTP 409 error**.

### The fix

Generate a private key **ONCE**, encode it as base64, and store it
as a Codemagic secure environment variable (`CODESIGN_KEY_B64`).
Every build decodes that env var back to `/tmp/cert_key.pem`, so the
SAME key is reused across builds. The Distribution cert created by
the first build now matches on every subsequent build —
`fetch-signing-files` downloads and reuses it (no `--create`, no 409).

## One-time setup (5 minutes)

### Step 1 — Get the persistent private key

Two files are provided in this repo's `upload/` folder:

- `shabdika_codesign_key.pem` — the raw private key (1708 bytes)
- `shabdika_codesign_key.b64` — the same key, base64-encoded
  (2280 chars, single line, no newlines)

Use the `.b64` file for the next step. (If you'd rather generate
your own key locally, run:
`openssl genrsa -out codesign_key.pem 2048`
then `base64 -w0 codesign_key.pem > codesign_key.b64`.)

### Step 2 — Store it in Codemagic as a secure env var

1. https://codemagic.io → your Shabdika app.
2. **App settings** (gear icon) → **Environment variables**.
3. Click **Add variable**.
4. Fill in:
   - **Variable name:** `CODESIGN_KEY_B64`
   - **Variable value:** paste the entire contents of
     `shabdika_codesign_key.b64` (one long line).
   - **Secure:** ✅ YES (this encrypts it at rest; only the build
     machine sees the decrypted value).
5. **Add** / Save.
6. The variable is now available as `$CODESIGN_KEY_B64` in every
   build of this app.

### Step 3 — Revoke the orphaned Distribution certs

Your Apple Developer account currently has 4 Distribution certs
(check at https://developer.apple.com/account/resources/certificates/list,
filter "Distribution"). None of them match the persistent key
from Step 1, so they'll all be "orphans" forever.

**Recommended:** revoke **3 of the 4** Distribution certs. Leave 1
untouched (for safety, in case it's used by another app like Book
Pen). This drops you to 1 active cert + 1 free slot.

After Step 3, the next Codemagic build will:
- Decode `CODESIGN_KEY_B64` → `/tmp/cert_key.pem` (the persistent key)
- `fetch-signing-files` (without `--create`) → no match (no cert was
  ever created with this key) → fall back to `--create`
- `--create` makes a NEW Distribution cert using the persistent key
  → now 2 active certs (1 leftover + 1 new) — within Apple's limit
- Build succeeds, IPA uploaded to TestFlight.

**Every subsequent build:**
- Decode `CODESIGN_KEY_B64` → same `/tmp/cert_key.pem`
- `fetch-signing-files` (without `--create`) → **MATCH!** The cert
  created by the first build matches the persistent key
- Downloads + reuses the existing cert → no `--create` → no 409
- Build succeeds.

### Step 4 — Trigger a Codemagic build

1. Codemagic → Shabdika → **Start new build**.
2. Workflow: **Shabdika iOS App Store Release**.
3. Branch: **main**.
4. **Start build**.
5. In the build log, look for:
   ```
   Using persistent code-signing private key from CODESIGN_KEY_B64
   ```
   This confirms the env var was decoded. The build will then either
   reuse an existing cert (if Step 3 was done earlier) or create a
   new one (first run after Step 3).

## Important security notes

- **Never commit `shabdika_codesign_key.pem` or `.b64` to git.**
  It's a private key. If leaked, anyone could sign apps as you.
  The provided file is in the local `upload/` folder only — it is
  NOT in the GitHub repo.
- The Codemagic "Secure" toggle on `CODESIGN_KEY_B64` encrypts the
  value at rest. Only the build machine can read the decrypted
  value during a build.
- If you ever suspect the key has been leaked, generate a new one
  locally, update `CODESIGN_KEY_B64` in Codemagic, and revoke the
  Distribution cert that was created with the old key. Then the
  next build will create a new cert with the new key.

## Troubleshooting

### Build still shows 409 after setup

- Verify `CODESIGN_KEY_B64` is set in Codemagic (App settings →
  Environment variables).
- Verify its value is the full base64 string from
  `shabdika_codesign_key.b64` (2280 chars, single line, no whitespace).
- Verify "Secure" is ON.
- Check the build log for the line:
  `Using persistent code-signing private key from CODESIGN_KEY_B64`
  If you see "WARNING: CODESIGN_KEY_B64 not set" instead, the env var
  isn't reaching the build — re-check Codemagic settings.

### Build fails with "private key does not match certificate"

This happens if a previous build created a cert with a DIFFERENT
key (before you set `CODESIGN_KEY_B64`). Fix: revoke that cert in
https://developer.apple.com/account/resources/certificates/list,
then re-run the build. The new build will create a fresh cert with
the persistent key.

### Want to rotate the key later

1. Generate new key: `openssl genrsa -out new_key.pem 2048`
2. Encode: `base64 -w0 new_key.pem > new_key.b64`
3. Update `CODESIGN_KEY_B64` in Codemagic with the new value.
4. Revoke the old Distribution cert (the one created with the old
   key) in Apple Developer portal.
5. Next build will create a new cert with the new key. All future
   builds reuse it.
