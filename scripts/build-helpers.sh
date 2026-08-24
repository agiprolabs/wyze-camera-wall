#!/usr/bin/env bash
#
# build-helpers.sh — build the native darwin/arm64 helper binaries.
#
# Mechanical translation of upstream's docker/Dockerfile (PRD V4 §3):
#   1. fetch go2rtc binary at the version the bridge pins
#   2. fetch video-rtc.js at that same version (go:embed'd into the WebUI)
#   3. CGO_ENABLED=0 go build the two Go binaries
#   4. ffmpeg — supplied separately, see PRD V4 §3.3
#
# Upstream ships linux images only; darwin/arm64 is our unsupported build,
# so everything here is pinned and recorded. See PRD V4 §14.

set -euo pipefail

BRIDGE_REPO="https://github.com/IDisposable/docker-wyze-bridge.git"
BRIDGE_TAG="${BRIDGE_TAG:-v4.5.0}"          # pinned; never track main
GOARCH_EXPECTED="arm64"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/.build"
UPSTREAM="$BUILD/upstream"
OUT="$BUILD/helpers"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m warn:\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m fail:\033[0m %s\n' "$*" >&2; exit 1; }

# --- preflight ---------------------------------------------------------------

[[ "$(uname -m)" == "arm64" ]] || die "must build on Apple Silicon (got $(uname -m))"
command -v go   >/dev/null || die "go not found — brew install go"
command -v git  >/dev/null || die "git not found"

log "go $(go version | awk '{print $3}') on $(uname -m)"

mkdir -p "$BUILD" "$OUT"

# --- 1. upstream source at a pinned tag --------------------------------------

if [[ -d "$UPSTREAM/.git" ]]; then
  log "reusing $UPSTREAM"
  git -C "$UPSTREAM" fetch --tags --quiet origin
else
  log "cloning $BRIDGE_REPO @ $BRIDGE_TAG"
  git clone --quiet --depth 1 --branch "$BRIDGE_TAG" "$BRIDGE_REPO" "$UPSTREAM"
fi
git -C "$UPSTREAM" checkout --quiet "$BRIDGE_TAG"
BRIDGE_SHA="$(git -C "$UPSTREAM" rev-parse HEAD)"
log "bridge $BRIDGE_TAG ($BRIDGE_SHA)"

# --- 2. go2rtc version comes FROM the Dockerfile, never hardcoded ------------
# Version skew between bridge and go2rtc is the most likely silent breakage.

DOCKERFILE="$UPSTREAM/docker/Dockerfile"
[[ -f "$DOCKERFILE" ]] || die "no docker/Dockerfile at $BRIDGE_TAG — upstream layout changed"

GO2RTC_VERSION="$(grep -Eo 'ARG[[:space:]]+GO2RTC_VERSION=[0-9.]+' "$DOCKERFILE" \
                  | head -1 | cut -d= -f2)"
[[ -n "$GO2RTC_VERSION" ]] || die "could not parse GO2RTC_VERSION from Dockerfile"
log "go2rtc version pinned by upstream: $GO2RTC_VERSION"

# --- 3. fetch go2rtc (macOS arm64) and video-rtc.js --------------------------

GO2RTC_URL="https://github.com/AlexxIT/go2rtc/releases/download/v${GO2RTC_VERSION}/go2rtc_mac_arm64.zip"
VIDEORTC_URL="https://github.com/AlexxIT/go2rtc/raw/v${GO2RTC_VERSION}/www/video-rtc.js"

fetch() { # url dest
  curl --fail --silent --show-error --location "$1" --output "$2" \
    || die "download failed: $1"
}

if [[ ! -x "$OUT/go2rtc" ]]; then
  log "downloading go2rtc_mac_arm64 v$GO2RTC_VERSION"
  fetch "$GO2RTC_URL" "$BUILD/go2rtc_mac_arm64.zip"
  rm -rf "$BUILD/go2rtc_unzip" && mkdir -p "$BUILD/go2rtc_unzip"
  unzip -q -o "$BUILD/go2rtc_unzip.zip" -d "$BUILD/go2rtc_unzip" 2>/dev/null \
    || unzip -q -o "$BUILD/go2rtc_mac_arm64.zip" -d "$BUILD/go2rtc_unzip"
  # the archive contains a single `go2rtc` binary
  found="$(find "$BUILD/go2rtc_unzip" -type f -name 'go2rtc*' | head -1)"
  [[ -n "$found" ]] || die "go2rtc binary not found inside archive"
  install -m 0755 "$found" "$OUT/go2rtc"
fi

# video-rtc.js is go:embed'd into the bridge WebUI — must land BEFORE go build
log "downloading video-rtc.js v$GO2RTC_VERSION"
fetch "$VIDEORTC_URL" "$UPSTREAM/internal/webui/static/video-rtc.js"

# --- 4. build the Go binaries for darwin/arm64 -------------------------------

build_go() { # cmd-path output-name
  log "building $2 (darwin/arm64, CGO_ENABLED=0)"
  ( cd "$UPSTREAM" && CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 \
      go build -trimpath -ldflags="-s -w" -o "$OUT/$2" "$1" )
}

build_go ./cmd/wyze-bridge wyze-bridge
build_go ./cmd/gwell-proxy gwell-proxy

# --- 5. verify architecture — a Rosetta build misses the entire point --------

for bin in wyze-bridge gwell-proxy go2rtc; do
  [[ -f "$OUT/$bin" ]] || die "missing $bin"
  archs="$(lipo -archs "$OUT/$bin" 2>/dev/null || echo unknown)"
  [[ "$archs" == *"$GOARCH_EXPECTED"* ]] || die "$bin is '$archs', expected $GOARCH_EXPECTED"
  [[ "$archs" == *x86_64* ]] && die "$bin contains x86_64 — refusing a Rosetta build"
  printf '    %-14s %s  %s\n' "$bin" "$archs" "$(du -h "$OUT/$bin" | cut -f1)"
done

# --- 6. ad-hoc codesign (dev). Developer ID + notarization: PRD V4 §3.2 ------

for bin in wyze-bridge gwell-proxy go2rtc; do
  codesign --force --sign - --timestamp=none "$OUT/$bin" 2>/dev/null \
    || warn "codesign failed for $bin"
done
log "ad-hoc signed (dev only — not notarized)"

# --- 7. provenance -----------------------------------------------------------

sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

cat > "$OUT/build-provenance.json" <<JSON
{
  "builtAt": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "builtOn": {
    "arch": "$(uname -m)",
    "macos": "$(sw_vers -productVersion)",
    "go": "$(go version | awk '{print $3}')"
  },
  "bridge": {
    "repo": "$BRIDGE_REPO",
    "tag": "$BRIDGE_TAG",
    "commit": "$BRIDGE_SHA"
  },
  "go2rtc": {
    "version": "$GO2RTC_VERSION",
    "source": "$GO2RTC_URL"
  },
  "signing": "ad-hoc",
  "checksums": {
    "wyze-bridge": "$(sha "$OUT/wyze-bridge")",
    "gwell-proxy": "$(sha "$OUT/gwell-proxy")",
    "go2rtc": "$(sha "$OUT/go2rtc")"
  }
}
JSON

log "provenance → $OUT/build-provenance.json"
log "done: $OUT"
