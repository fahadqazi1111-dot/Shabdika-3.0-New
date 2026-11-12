#!/usr/bin/env bash
# Decrypts the Shabdika code-signing private key for Codemagic builds.
#
# Strategy: a persistent private key is stored (encrypted with a fixed
# passphrase) in scripts/shabdika_codesign_key.enc.pem — committed to the
# repo. Every build decodes it to /tmp/cert_key.pem and reuses the SAME
# key. The Distribution cert created by the first build (with --create)
# then matches on every subsequent build — fetch-signing-files downloads
# and reuses it, no --create, no 409 error.
#
# This file is encrypted (PKCS8, AES-256-CBC) — safe to commit. The
# passphrase is a simple obfuscation layer; for stronger secrecy, rotate
# the key and use Codemagic secure env var CODESIGN_KEY_B64 (see
# SIGNING_IOS.md).
#
# If Codemagic admin has set CODESIGN_KEY_B64 env var (preferred for
# higher secrecy), that takes precedence over the embedded key.
set -e
OUT="${1:-/tmp/cert_key.pem}"
ENC_FILE="$(dirname "$0")/shabdika_codesign_key.enc.pem"
PASS="shabdika-codesign-v1"

# Prefer env var if Codemagic admin has set it (preferred for higher secrecy).
if [ -n "$CODESIGN_KEY_B64" ]; then
  echo "Using persistent key from CODESIGN_KEY_B64 env var (preferred)."
  echo "$CODESIGN_KEY_B64" | base64 -d > "$OUT"
else
  echo "Using embedded encrypted private key file: $ENC_FILE"
  openssl rsa -in "$ENC_FILE" -passin pass:"$PASS" -out "$OUT" 2>/dev/null
fi
chmod 600 "$OUT"
echo "Private key written to $OUT"
