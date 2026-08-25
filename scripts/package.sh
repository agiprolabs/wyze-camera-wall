#!/usr/bin/env bash
#
# package.sh — build a distributable release archive.
#
# Produces a tarball that installs with no toolchain at all: no Go, no Node, no
# Homebrew, no Xcode. Everything inside is a prebuilt arm64 binary.
#
#   ./scripts/package.sh              → dist/CameraWall-<version>-arm64.tar.gz
#   CAMERAWALL_VERSION=1.0.0 ./...    → override the version

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${CAMERAWALL_VERSION:-0.1.0}"
BUILD="$ROOT/.build"
STAGE="$BUILD/stage/CameraWall-$VERSION"
DIST="$ROOT/dist"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m fail:\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(uname -m)" == "arm64" ]] || die "Apple Silicon required"

log "building everything"
CAMERAWALL_VERSION="$VERSION" "$ROOT/scripts/build-app.sh" >/dev/null

[[ -d "$BUILD/CameraWall.app" ]] || die "CameraWall.app missing"
[[ -x "$BUILD/bin/camerawall" ]] || die "camerawall missing"
[[ -x "$BUILD/bin/go2rtc" ]]     || die "go2rtc missing — run scripts/fetch-go2rtc.sh"

rm -rf "$STAGE" "$DIST"
mkdir -p "$STAGE/bin" "$STAGE/launchd" "$DIST"

log "staging"
cp -R "$BUILD/CameraWall.app" "$STAGE/"
for b in camerawall go2rtc display-tool rtsp-probe; do
  cp "$BUILD/bin/$b" "$STAGE/bin/"
done
cp "$ROOT"/launchd/*.plist "$STAGE/launchd/"
cp "$ROOT/LICENSE" "$ROOT/THIRD-PARTY-LICENSES.md" "$STAGE/"
[[ -f "$BUILD/bin/go2rtc-provenance.json" ]] && cp "$BUILD/bin/go2rtc-provenance.json" "$STAGE/"

# The installer in a release resolves paths relative to itself, so it needs a
# layout that mirrors a source checkout closely enough for install.sh to work
# unmodified. Keeping one installer avoids the two drifting apart.
mkdir -p "$STAGE/scripts" "$STAGE/.build/bin"
cp "$ROOT/scripts/install.sh" "$STAGE/scripts/"
cp -R "$BUILD/CameraWall.app" "$STAGE/.build/"
for b in camerawall go2rtc display-tool rtsp-probe; do
  cp "$BUILD/bin/$b" "$STAGE/.build/bin/"
done

cat > "$STAGE/README.txt" <<TXT
Camera Wall $VERSION — Wyze cameras on a TV, natively on macOS.

REQUIREMENTS
  Apple Silicon Mac, macOS 14 or later.
  Nothing else. No Docker, no Go, no Node, no Homebrew, no Xcode.

INSTALL
  ./scripts/install.sh

  Then open http://127.0.0.1:5081 and follow the setup steps.

  The installer asks for your password once, to disable sleep and enable
  restart-after-power-failure. Skip that with:  ./scripts/install.sh --no-power

WHAT YOU NEED
  A Wyze account, plus an API ID and API Key from
  https://developer-api-console.wyze.com/#/apikey/view

  Two-factor authentication must be OFF on that account — the streaming
  engine cannot answer a 2FA challenge. Consider a dedicated Wyze account
  for the appliance with your cameras shared to it.

UNATTENDED OPERATION
  For the wall to return by itself after a power cut, macOS needs automatic
  login, which requires FileVault to be off. The installer reports where you
  stand and does not change it for you.

UNINSTALL
  ./scripts/install.sh --uninstall

TROUBLESHOOTING
  bin/rtsp-probe rtsp://127.0.0.1:8554/<camera> 15
  Logs: ~/Library/Logs/CameraWall/

LICENCE
  MIT (see LICENSE). Bundles go2rtc, also MIT — see THIRD-PARTY-LICENSES.md.
  Not affiliated with Wyze Labs.
TXT

log "verifying every binary is arm64"
fail=0
while IFS= read -r f; do
  archs="$(lipo -archs "$f" 2>/dev/null || true)"
  [[ -z "$archs" ]] && continue
  if [[ "$archs" != *arm64* || "$archs" == *x86_64* ]]; then
    echo "    BAD  $f ($archs)"; fail=1
  else
    printf '    ok   %-46s %s\n' "${f#$STAGE/}" "$archs"
  fi
done < <(find "$STAGE" -type f -perm +111 ! -name '*.sh' ! -name '*.plist')
[[ $fail -eq 0 ]] || die "non-arm64 binaries in the release"

log "archiving"
ARCHIVE="$DIST/CameraWall-$VERSION-arm64.tar.gz"
tar -czf "$ARCHIVE" -C "$BUILD/stage" "CameraWall-$VERSION"
shasum -a 256 "$ARCHIVE" | tee "$ARCHIVE.sha256"

rm -rf "$BUILD/stage"

log "done"
echo "    $ARCHIVE  ($(du -h "$ARCHIVE" | cut -f1))"
echo
echo "  Recipients need only: tar -xzf <archive> && cd CameraWall-$VERSION && ./scripts/install.sh"
echo
echo "  NOTE: binaries are ad-hoc signed, not notarized. Gatekeeper will warn on"
echo "        another Mac. For public distribution, sign with a Developer ID and"
echo "        notarize — see docs/BUILDING.md."
