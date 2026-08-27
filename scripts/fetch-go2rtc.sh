#!/usr/bin/env bash
#
# fetch-go2rtc.sh — download the go2rtc binary Camera Wall streams through.
#
# go2rtc (MIT, github.com/AlexxIT/go2rtc) does the actual work: it speaks
# Wyze's P2P protocol natively and serves RTSP on loopback. We build it from
# a pinned source tag rather than downloading a release, because Camera Wall
# patches it to expose pan/tilt over the live TUTK session (see
# patches/ and docs/superpowers/specs/2026-08-26-ptz-directional-controls-design.md).
# Building requires Go. Installing from a release tarball still does not.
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

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m fail:\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(uname -m)" == "arm64" ]] || die "Apple Silicon required (got $(uname -m))"

mkdir -p "$OUT"

if [[ -x "$OUT/go2rtc" ]] && [[ "${FORCE:-0}" != "1" ]]; then
  have="$("$OUT/go2rtc" --version 2>&1 | head -1 || true)"
  log "go2rtc already present (${have:-unknown}); FORCE=1 to re-download"
  exit 0
fi

SRC_URL="https://github.com/AlexxIT/go2rtc/archive/refs/tags/v${VERSION}.tar.gz"
PATCHES="$ROOT/patches"

command -v go >/dev/null || die "Go is required to build go2rtc (brew install go)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

log "downloading go2rtc v$VERSION source"
# NOTE: this script is not agent-run; curl here is the build toolchain, not an
# agent HTTP call.
curl --fail --location --progress-bar "$SRC_URL" -o "$tmp/src.tar.gz" \
  || die "source download failed: $SRC_URL"

mkdir -p "$tmp/src"
tar -xzf "$tmp/src.tar.gz" -C "$tmp/src" --strip-components=1

applied=()
shopt -s nullglob
for p in "$PATCHES"/*.patch; do
  log "applying $(basename "$p")"
  git -C "$tmp/src" apply --whitespace=nowarn "$p" \
    || die "patch failed to apply: $(basename "$p") (upstream may have moved)"
  applied+=("$(basename "$p"):$(shasum -a 256 "$p" | cut -d' ' -f1)")
done
shopt -u nullglob

log "building go2rtc (this pulls the full module graph on first run)"
( cd "$tmp/src" && CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath -o "$OUT/go2rtc" . ) \
  || die "go build failed"

# A stray GOARCH in the environment (or one slipping in from a future edit
# above) would otherwise silently produce an x86_64 binary that install.sh
# happily installs on this Apple-Silicon-only appliance. Verify the output
# for real rather than trusting the flags we just passed.
archs="$(lipo -archs "$OUT/go2rtc")"
[[ "$archs" == *arm64* ]] || die "built $archs, expected arm64"

sha256="$(shasum -a 256 "$OUT/go2rtc" | cut -d' ' -f1)"

patches_json=""
if [[ ${#applied[@]} -gt 0 ]]; then
  patches_json="$(printf '"%s",' "${applied[@]}" | sed 's/,$//')"
fi

printf '{\n  "tag": "v%s",\n  "source": "%s",\n  "patches": [%s],\n  "builtAt": "%s",\n  "sha256": "%s",\n  "license": "MIT"\n}\n' \
  "$VERSION" "$SRC_URL" \
  "$patches_json" \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  "$sha256" \
  > "$OUT/go2rtc-provenance.json"

log "go2rtc v$VERSION built from source"
