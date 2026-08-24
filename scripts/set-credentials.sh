#!/usr/bin/env bash
#
# set-credentials.sh — store Wyze credentials in the macOS Keychain.
#
# PRD V4 §4.1: secrets live in the Keychain, not a plaintext .env. Keychain
# items are encrypted at rest even with FileVault off, which is the
# compensating control the appliance needs when auto-login requires
# FileVault to be disabled.
#
# Values are read with `read -s` and never echoed, never logged, and never
# written to disk in plaintext.

set -euo pipefail

SERVICE="CameraWall"

echo "Wyze credentials → macOS Keychain (service: $SERVICE)"
echo
echo "Four values are mandatory. The API ID and Key come from:"
echo "  https://developer-api-console.wyze.com/#/apikey/view"
echo
echo "WYZE_TOTP_KEY is the TOTP *secret* from your authenticator app"
echo "(the long base32 string behind the QR code) — NOT a 6-digit code."
echo "It is what allows the bridge to log in unattended after a reboot."
echo "Leave it blank if the account has no 2FA."
echo

store() { # name prompt required
  local name="$1" prompt="$2" required="$3" value=""
  while :; do
    printf '%s: ' "$prompt"
    read -rs value; echo
    if [[ -z "$value" && "$required" == "yes" ]]; then
      echo "  required — try again" >&2; continue
    fi
    break
  done
  if [[ -z "$value" ]]; then
    security delete-generic-password -s "$SERVICE" -a "$name" >/dev/null 2>&1 || true
    echo "  $name: cleared"
    return
  fi
  security add-generic-password -U -s "$SERVICE" -a "$name" -w "$value" \
    && echo "  $name: stored"
}

store WYZE_EMAIL    "Wyze account email      " yes
store WYZE_PASSWORD "Wyze account password   " yes
store WYZE_API_ID   "Wyze API ID             " yes
store WYZE_API_KEY  "Wyze API Key            " yes
store WYZE_TOTP_KEY "Wyze TOTP secret (blank if no 2FA)" no

echo
echo "Stored. Verify with:  ./scripts/run-bridge.sh"
echo "Inspect/revoke in Keychain Access under service '$SERVICE'."
