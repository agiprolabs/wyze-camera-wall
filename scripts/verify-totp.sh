#!/usr/bin/env bash
#
# verify-totp.sh — prove the stored TOTP secret is the one Wyze actually paired.
#
# Why this exists: a wrong or stale WYZE_TOTP_KEY fails silently. Everything
# looks fine until the bridge has to log in unattended — typically after a
# power cut, at night, with nobody there. This is the cheapest possible check
# that the appliance can generate the same codes your authenticator does.
#
# Generates a code from the Keychain secret. You compare it against your
# authenticator app. Match => unattended login will work.
#
# The secret is read into memory and never printed.

set -euo pipefail

SERVICE="CameraWall"
ACCOUNT="WYZE_TOTP_KEY"

if ! security find-generic-password -s "$SERVICE" -a "$ACCOUNT" >/dev/null 2>&1; then
  echo "No $ACCOUNT stored. Enter it in the dashboard first." >&2
  exit 1
fi

secret="$(security find-generic-password -s "$SERVICE" -a "$ACCOUNT" -w 2>/dev/null)" || {
  echo "Could not read the secret (authorization cancelled?)." >&2
  echo "If macOS keeps prompting, run scripts/repair-keychain.sh first." >&2
  exit 1
}

SECRET="$secret" python3 - <<'PY'
import base64, hmac, hashlib, os, struct, time, sys, re

raw = os.environ["SECRET"]
# Authenticator secrets are base32, often shown in space-separated groups and
# sometimes without padding. Normalise before decoding.
s = re.sub(r"\s+", "", raw).upper()
s += "=" * (-len(s) % 8)

try:
    key = base64.b32decode(s, casefold=True)
except Exception:
    print("The stored value is not valid base32.")
    print()
    print("This usually means a 6-digit code was pasted instead of the setup")
    print("key. The secret is the long string behind the QR code — reveal it")
    print("with 'enter manually' / 'can't scan' during pairing.")
    sys.exit(1)

if len(key) < 10:
    print("The stored secret decodes to only %d bytes, which is shorter than any" % len(key))
    print("real TOTP secret. It is probably truncated or mistyped.")
    sys.exit(1)

def totp(counter):
    mac = hmac.new(key, struct.pack(">Q", counter), hashlib.sha1).digest()
    off = mac[-1] & 0x0F
    code = struct.unpack(">I", mac[off:off+4])[0] & 0x7FFFFFFF
    return "%06d" % (code % 1_000_000)

now = int(time.time())
counter, remaining = now // 30, 30 - (now % 30)

print()
print("  current code   %s" % totp(counter))
print("  valid for      %d seconds" % remaining)
if remaining < 5:
    print("  next code      %s   (this one is about to roll)" % totp(counter + 1))
print()
print("Compare against your authenticator app.")
print()
print("  match     -> the appliance can sign in unattended. Done.")
print("  no match  -> the stored secret is not the one Wyze paired. Re-pair 2FA")
print("               in the Wyze app, capture the new key via 'enter manually',")
print("               and save it in the dashboard.")
PY
