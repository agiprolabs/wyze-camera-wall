#!/usr/bin/env bash
#
# dev-testcam.sh — synthetic camera fixture for app development.
#
# Runs a standalone go2rtc serving N test patterns as H.264 over RTSP, so the
# app, the RTSP client and the wall grid can all be built and tested WITHOUT
# Wyze credentials or real cameras.
#
# Deliberately on a separate port range from the real bridge (1x8xx) so both
# can run at once — develop against synthetic tiles while real cameras stream.
#
#   RTSP   rtsp://127.0.0.1:18554/testcam1 .. testcamN
#   HLS    http://127.0.0.1:18888/testcam1  (Phase 4 AVPlayer scaffolding)
#   API    http://127.0.0.1:11984
#
# Encoded with h264_videotoolbox — hardware encode on Apple Silicon, so a
# 9-tile fixture costs almost nothing.

set -euo pipefail

CAMS="${1:-4}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GO2RTC="$ROOT/.build/helpers/go2rtc"
RUN="${TMPDIR:-/tmp}/camerawall-testcam"

[[ -x "$GO2RTC" ]] || { echo "no go2rtc — run scripts/build-helpers.sh" >&2; exit 1; }
command -v ffmpeg >/dev/null || { echo "ffmpeg required (brew install ffmpeg)" >&2; exit 1; }

mkdir -p "$RUN"

# drawtext needs libfreetype, which the default Homebrew ffmpeg bottle omits.
# Label the tiles when it's available; fall back to lavfi's own patterns when
# it isn't. `testsrc` carries a built-in running timer either way, which is
# what latency measurement actually needs.
if ffmpeg -hide_banner -filters 2>/dev/null | grep -q ' drawtext '; then
  HAVE_DRAWTEXT=1
else
  HAVE_DRAWTEXT=0
  echo "note: ffmpeg has no drawtext filter — tiles unlabelled." >&2
  echo "      cam1 uses testsrc, whose built-in timer still measures latency." >&2
fi

{
  cat <<YAML
api:    { listen: "127.0.0.1:11984" }
rtsp:   { listen: "127.0.0.1:18554" }
hls:    { listen: "127.0.0.1:18888" }
webrtc: { listen: "" }
log:    { level: warn }
streams:
YAML
  # Distinct pattern + label per camera so tiles are visually
  # distinguishable — catches grid ordering and stream-mixup bugs that a
  # wall of identical test patterns would hide.
  for i in $(seq 1 "$CAMS"); do
    # cam1 is always `testsrc` — its built-in timer is the latency reference.
    case $((i % 4)) in
      1) src="testsrc=size=1280x720:rate=30" ;;
      2) src="smptebars=size=1280x720:rate=30" ;;
      3) src="rgbtestsrc=size=1280x720:rate=30" ;;
      *) src="testsrc2=size=1280x720:rate=30" ;;
    esac
    vf=""
    if [[ $HAVE_DRAWTEXT -eq 1 ]]; then
      vf=" -vf drawtext=text=CAM${i}:fontsize=96:fontcolor=white:box=1:boxcolor=black@0.6:x=40:y=40"
    fi
    printf '  testcam%d: "exec:ffmpeg -hide_banner -loglevel error -re -f lavfi -i %s%s -c:v h264_videotoolbox -realtime 1 -g 30 -b:v 2M -pix_fmt yuv420p -f rtsp {output}"\n' \
      "$i" "$src" "$vf"
  done
} > "$RUN/go2rtc.yaml"

echo "==> $CAMS synthetic cameras"
for i in $(seq 1 "$CAMS"); do echo "      rtsp://127.0.0.1:18554/testcam$i"; done
echo "==> HLS  http://127.0.0.1:18888/testcam1"
echo "==> API  http://127.0.0.1:11984"
echo "    (clock overlay makes glass-to-glass latency measurable by camera)"
echo

cd "$RUN"
export PATH="$(dirname "$(command -v ffmpeg)"):$PATH"
exec "$GO2RTC" -config go2rtc.yaml
