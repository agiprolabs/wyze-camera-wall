#!/usr/bin/env bash
#
# build-app.sh — compile CameraWall.app and the rtsp-probe tool.
#
# Uses swiftc directly rather than SwiftPM. That is not a workaround for this
# machine alone: it means the project builds with only Xcode Command Line Tools,
# no full Xcode install, which matters for an appliance you provision headless.
# (It is also required here — see docs/BUILDING.md.)

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/.build"
APP="$BUILD/CameraWall.app"
TARGET="arm64-apple-macosx14.0"
VERSION="${CAMERAWALL_VERSION:-0.1.0}"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m fail:\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(uname -m)" == "arm64" ]] || die "Apple Silicon required (got $(uname -m))"
command -v xcrun >/dev/null || die "Xcode Command Line Tools required: xcode-select --install"

KIT=("$ROOT"/Sources/CameraWallKit/RTSP/*.swift "$ROOT"/Sources/CameraWallKit/*.swift)
APP_SOURCES=("$ROOT"/Sources/CameraWallApp/*.swift)

mkdir -p "$BUILD/bin"

# --- go2rtc: downloaded, not built -------------------------------------------

if [[ ! -x "$BUILD/bin/go2rtc" ]]; then
  log "fetching go2rtc"
  "$ROOT/scripts/fetch-go2rtc.sh"
fi

# --- dashboard + control plane ------------------------------------------------

if command -v npm >/dev/null && [[ -d "$ROOT/web/node_modules" ]]; then
  log "building setup dashboard"
  ( cd "$ROOT/web" && npm run build >/dev/null )
else
  log "skipping dashboard build (npm or node_modules missing — using committed dist)"
fi

if command -v go >/dev/null; then
  log "building camerawall control plane"
  ( cd "$ROOT" && CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 \
      go build -trimpath -ldflags="-s -w" -o "$BUILD/bin/camerawall" ./cmd/camerawall )
else
  log "skipping control plane (go not installed)"
fi

log "building display-tool"
xcrun --sdk macosx swiftc -target "$TARGET" -swift-version 5 -O \
  -o "$BUILD/bin/display-tool" "$ROOT/Sources/DisplayTool/main.swift"

# --- rtsp-probe: headless diagnostics ---------------------------------------

log "building rtsp-probe"
xcrun --sdk macosx swiftc -target "$TARGET" -swift-version 5 -O \
  -o "$BUILD/bin/rtsp-probe" \
  "${KIT[@]}" "$ROOT/Sources/RTSPProbe/main.swift"

# --- CameraWall.app ----------------------------------------------------------

log "building CameraWall"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"

xcrun --sdk macosx swiftc -target "$TARGET" -swift-version 5 -O \
  -o "$APP/Contents/MacOS/CameraWall" \
  "${KIT[@]}" "${APP_SOURCES[@]}"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>CameraWall</string>
    <key>CFBundleDisplayName</key><string>Camera Wall</string>
    <key>CFBundleIdentifier</key><string>com.camerawall.app</string>
    <key>CFBundleExecutable</key><string>CameraWall</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <!-- An appliance must not be napped: throttling a long-running
         foreground-idle app shows up as frame stutter. -->
    <key>NSAppSleepDisabled</key><true/>
    <key>NSSupportsSuddenTermination</key><false/>
    <key>NSSupportsAutomaticTermination</key><false/>
    <!-- Streams are plain RTSP/HTTP on loopback. -->
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

log "bundling helpers"
for helper in go2rtc camerawall display-tool rtsp-probe; do
  [[ -f "$BUILD/bin/$helper" ]] && cp "$BUILD/bin/$helper" "$APP/Contents/Helpers/"
done
[[ -f "$BUILD/bin/go2rtc-provenance.json" ]] && \
  cp "$BUILD/bin/go2rtc-provenance.json" "$APP/Contents/Resources/"

# Ad-hoc signing. Developer ID + notarization is the production path; see
# docs/BUILDING.md.
log "signing (ad-hoc)"
find "$APP/Contents/Helpers" -type f -perm +111 2>/dev/null | while read -r f; do
  codesign --force --sign - "$f" 2>/dev/null || true
done
codesign --force --deep --sign - "$APP" 2>/dev/null || log "codesign failed (unsigned build)"

log "verifying architecture"
archs="$(lipo -archs "$APP/Contents/MacOS/CameraWall")"
[[ "$archs" == *arm64* ]] || die "built $archs, expected arm64"
[[ "$archs" == *x86_64* ]] && die "contains x86_64 — refusing a Rosetta build"
echo "    CameraWall     $archs"

log "done"
echo "    app    $APP"
echo "    probe  $BUILD/bin/rtsp-probe"
echo
echo "  open $APP --args --fullscreen"
