#!/usr/bin/env bash
#
# test.sh — run the CameraWallKit test suite.
#
# Uses plain swiftc rather than `swift test`. SwiftPM cannot build on a machine
# with only CommandLineTools: the shipped libPackageDescription.dylib exports no
# symbols, so every manifest fails to link. See docs/BUILDING.md.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/.build/test"
mkdir -p "$OUT"

echo "==> go test"
( cd "$ROOT" && go test ./... )

# Sources under test, plus the harness. The harness re-declares nothing, so the
# kit's internals are visible without needing @testable.
SOURCES=(
  "$ROOT/Sources/CameraWallKit/RTSP/H264Depacketizer.swift"
  "$ROOT/Sources/CameraWallKit/RTSP/SDP.swift"
  "$ROOT/Sources/CameraWallKit/RTSP/RTSPClient.swift"
  "$ROOT/Tests/Runner/main.swift"
)

echo "==> compiling tests"
xcrun --sdk macosx swiftc \
  -target arm64-apple-macosx14.0 \
  -swift-version 5 \
  -O \
  -o "$OUT/run-tests" \
  "${SOURCES[@]}"

echo "==> running"
"$OUT/run-tests"
