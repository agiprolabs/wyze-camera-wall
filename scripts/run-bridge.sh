#!/usr/bin/env bash
#
# run-bridge.sh — dev harness for the native bridge.
#
# This encodes the helper-resolution rules the app must also honour
# (see docs/NATIVE-PORT-NOTES.md):
#
#   go2rtc      cwd/./go2rtc → /usr/local/bin → /usr/bin → PATH.  NO env override,
#               so we run with cwd = helpers dir AND prepend it to PATH.
#   gwell-proxy GWELL_BINARY → PATH → /usr/local/bin → ./gwell-proxy
#   ffmpeg      PATH only, no override — must be reachable by the child.
#
# Credentials come from the Keychain when present, else .env, else the
# environment. See scripts/set-credentials.sh.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPERS="$ROOT/.build/helpers"
SUPPORT="$HOME/Library/Application Support/CameraWall"
STATE="$SUPPORT/state"
LOGDIR="$HOME/Library/Logs/CameraWall"

[[ -x "$HELPERS/wyze-bridge" ]] || { echo "no helpers — run scripts/build-helpers.sh" >&2; exit 1; }

mkdir -p "$STATE" "$LOGDIR"

# --- credentials -------------------------------------------------------------
# Keychain first (production path), .env second (dev only).

kc() { security find-generic-password -s "CameraWall" -a "$1" -w 2>/dev/null || true; }

: "${WYZE_EMAIL:=$(kc WYZE_EMAIL)}"
: "${WYZE_PASSWORD:=$(kc WYZE_PASSWORD)}"
: "${WYZE_API_ID:=$(kc WYZE_API_ID)}"
: "${WYZE_API_KEY:=$(kc WYZE_API_KEY)}"
: "${WYZE_TOTP_KEY:=$(kc WYZE_TOTP_KEY)}"

if [[ -z "$WYZE_EMAIL" && -f "$ROOT/.env" ]]; then
  set -a; . "$ROOT/.env"; set +a
fi

if [[ -z "${WYZE_EMAIL:-}" ]]; then
  cat >&2 <<'MSG'
No Wyze credentials found.

  Four values are mandatory, plus TOTP if the account has 2FA:
    WYZE_EMAIL  WYZE_PASSWORD  WYZE_API_ID  WYZE_API_KEY  [WYZE_TOTP_KEY]

  API ID and Key come from:
    https://developer-api-console.wyze.com/#/apikey/view

  Store them with:  scripts/set-credentials.sh

Starting anyway — the bridge will boot and report an `auth` issue.
MSG
fi

export WYZE_EMAIL WYZE_PASSWORD WYZE_API_ID WYZE_API_KEY WYZE_TOTP_KEY

# --- bridge configuration ----------------------------------------------------

export STATE_DIR="$STATE"
export SNAPSHOT_PATH="$SUPPORT/media/snapshots/{cam_name}/%Y-%m-%d"
export GWELL_BINARY="$HELPERS/gwell-proxy"
export LOG_LEVEL="${LOG_LEVEL:-info}"

# ffmpeg: prefer a bundled static build, fall back to Homebrew for dev.
FFMPEG_DIR=""
[[ -x "$HELPERS/ffmpeg" ]] && FFMPEG_DIR="$HELPERS"
[[ -z "$FFMPEG_DIR" ]] && command -v ffmpeg >/dev/null && FFMPEG_DIR="$(dirname "$(command -v ffmpeg)")"

export PATH="$HELPERS${FFMPEG_DIR:+:$FFMPEG_DIR}:$PATH"

echo "==> helpers   $HELPERS"
echo "==> state     $STATE"
echo "==> ffmpeg    ${FFMPEG_DIR:-<none — snapshots and OG cameras unavailable>}"
echo "==> webui     http://127.0.0.1:5080"
echo "==> go2rtc    http://127.0.0.1:1984   rtsp://127.0.0.1:8554/<cam>"
echo

# cwd must be the helpers dir so findGo2RTCBinary()'s "./go2rtc" probe hits.
cd "$HELPERS"
exec ./wyze-bridge "$@"
