#!/usr/bin/env bash
#
# fetch-go2rtc.sh — download the go2rtc binary Camera Wall streams through.
#
# go2rtc (MIT, github.com/AlexxIT/go2rtc) does the actual work: it speaks
# Wyze's P2P protocol natively and serves RTSP on loopback. It publishes macOS
# arm64 builds, so there is nothing to compile — which is what lets Camera Wall
# install without Go, Node, Homebrew or Xcode.
#
#   ./scripts/fetch-go2rtc.sh            pinned version
#   GO2RTC_VERSION=1.9.15 ./scripts/...  override

set -euo pipefail

# Pinned deliberately. The Wyze source arrived in 1.9.14, and a floating
# "latest" would let an upstream release change streaming behaviour on an
# appliance without anyone deciding to.
VERSION="${GO2RTC_VERSION:-1.9.14}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/.build/bin"
ARCHIVE="go2rtc_mac_arm64.zip"
URL="https://github.com/AlexxIT/go2rtc/releases/download/v${VERSION}/${ARCHIVE}"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m fail:\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(uname -m)" == "arm64" ]] || die "Apple Silicon required (got $(uname -m))"

mkdir -p "$OUT"

if [[ -x "$OUT/go2rtc" ]] && [[ "${FORCE:-0}" != "1" ]]; then
  have="$("$OUT/go2rtc" --version 2>&1 | head -1 || true)"
  log "go2rtc already present (${have:-unknown}); FORCE=1 to re-download"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

log "downloading go2rtc v$VERSION"
curl --fail --location --progress-bar "$URL" -o "$tmp/$ARCHIVE" \
  || die "download failed: $URL"

unzip -q -o "$tmp/$ARCHIVE" -d "$tmp"
binary="$(find "$tmp" -type f -name 'go2rtc*' ! -name '*.zip' | head -1)"
[[ -n "$binary" ]] || die "no go2rtc binary inside $ARCHIVE"

install -m 0755 "$binary" "$OUT/go2rtc"

archs="$(lipo -archs "$OUT/go2rtc" 2>/dev/null || echo unknown)"
[[ "$archs" == *arm64* ]] || die "downloaded binary is '$archs', expected arm64"

# Ad-hoc sign so Gatekeeper does not block a binary pulled from the internet.
codesign --force --sign - "$OUT/go2rtc" 2>/dev/null || true

cat > "$OUT/go2rtc-provenance.json" <<JSON
{
  "component": "go2rtc",
  "version": "$VERSION",
  "license": "MIT",
  "source": "$URL",
  "sha256": "$(shasum -a 256 "$OUT/go2rtc" | cut -d' ' -f1)"
}
JSON

log "go2rtc v$VERSION ready ($archs)"
