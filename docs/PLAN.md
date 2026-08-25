# Build Plan — CameraWall

> **Update:** phases below were written against a docker-wyze-bridge stack.
> That dependency is gone; go2rtc speaks Wyze P2P natively. The gates still
> describe what has to be true, but the bridge-specific steps no longer apply.


Working plan for implementing `wyze-camera-wall-prd-v4-native-mac.md`. Tracks actual progress; update as gates pass.

## Build host

This machine **is** the reference platform, so development and the appliance target are the same hardware. No cross-compilation, no emulation.

```text
Apple M4 · arm64
macOS 26.1 (25B78)          — PRD targets 26.5+; dev on 26.1, re-verify before production
Swift 6.2.1                 — CommandLineTools
LAN <host LAN address> (en0)
ffmpeg + ffplay             — /opt/homebrew/bin, used for Gate 4 verification
```

### Toolchain gaps

| Need | Status | Action |
|---|---|---|
| Go 1.26.4+ | missing | `brew install go` |
| Xcode | absent — CommandLineTools only | Build with **SwiftPM**, not `xcodebuild`. See below. |
| Swift stdlib usable | ✅ **fixed** | CLT shipped a duplicate `SwiftBridging` modulemap (stale 2023 `module.modulemap` beside the current `bridging.modulemap`), breaking every `import AppKit`/`Foundation`. Stale file removed; backup at `~/module.modulemap.bak`. Verified: AppKit + AVFoundation + VideoToolbox compile, 79s failing → 12s passing. |
| Developer ID cert | assume absent | Ad-hoc sign for dev (V4 §3.2 permits it; record the choice) |

**SwiftPM instead of Xcode.** CommandLineTools ships the macOS SDK with AppKit, SwiftUI, AVFoundation and VideoToolbox, so `swift build` can produce the GUI executable. The `.app` bundle is assembled by a script — `Info.plist` plus the `Contents/` tree — rather than by Xcode. This keeps the whole build reproducible from the command line, which the appliance install wants anyway. Revisit only if something needs a real Xcode project (it shouldn't).

---

## Phase 1 — Native helpers (V4 Gate 2) ✅ DONE

**No credentials required.** Fully executable now.

- [x] Install Go (1.27.0)
- [x] `scripts/build-helpers.sh`:
  - [x] Clone `IDisposable/docker-wyze-bridge` at a **pinned tag** (v4.5.0) into `.build/upstream/`
  - [x] Parse `GO2RTC_VERSION` out of `docker/Dockerfile` — never hardcode (V4 §3.1)
  - [x] Download `go2rtc_mac_arm64` + `video-rtc.js` at that exact version
  - [x] `CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build` → `wyze-bridge`, `gwell-proxy`
  - [x] `lipo -archs` on all three; **fail on `x86_64`**
  - [x] Ad-hoc codesign
  - [x] Emit `build-provenance.json` (bridge tag, go2rtc version, checksums)
- [x] Launch `wyze-bridge` with no credentials; confirms boot + `wyzeapi/auth` on `/api/health`

**Exit:** ✅ three native arm64 binaries that run, and a bridge that reports its
own failure correctly. Findings in `docs/NATIVE-PORT-NOTES.md`.

### Phase 1b — synthetic camera fixture ✅ DONE

`scripts/dev-testcam.sh N` serves N test patterns as H.264 over RTSP from a
standalone go2rtc on a separate port range (18554/18888/11984), hardware-encoded
with `h264_videotoolbox`.

**This unblocks Phases 4–6 without Wyze credentials** — the app, the RTSP
client and the grid can all be built and tested against synthetic tiles, and
real cameras simply appear alongside them later. Verified: 4 concurrent
1280x720@30 H.264 streams.

The no-credentials boot is a real test, not a formality — V4 §4.3 requires `auth` to surface distinctly, and this is the cheapest way to confirm the bridge does raise it.

## Phase 2 — Background auth (V4 Gate 3)

**Blocked: needs Wyze credentials.**

Required — all four are mandatory, plus TOTP if the account has 2FA:

```text
WYZE_EMAIL       WYZE_API_ID      ← both API values from
WYZE_PASSWORD    WYZE_API_KEY        developer-api-console.wyze.com/#/apikey/view
WYZE_TOTP_KEY    ← the TOTP *secret*, not a 6-digit code. Required for unattended login.
```

- [ ] Store in Keychain (`scripts/set-credentials.sh`); `.env` fallback for dev only
- [ ] Authenticate; confirm `auth` issue clears
- [ ] Enumerate cameras; **record transport family per camera** → `docs/CAMERAS.md`
- [ ] Confirm `STATE_DIR` persistence across a restart (no full re-login)

**Exit:** unattended auth, cameras discovered, transports documented.

## Phase 3 — Streams (V4 Gate 4) — the hard barrier

- [ ] `ffplay -fflags nobuffer -flags low_delay rtsp://127.0.0.1:8554/<cam>` per camera
- [ ] All target cameras concurrent
- [ ] Measure baseline latency and daemon CPU (sustained CPU ⇒ something is transcoding)
- [ ] 24h soak

**No substantial app work before this passes.** If the streams aren't stable, nothing downstream matters.

## Phase 4 — App shell on scaffolding (V4 Gate 5)

Cheap transport deliberately: `AVPlayer` + `AVPlayerLayer` against go2rtc HLS (`:8888`). ~50 lines, no custom media code. **Latency will be poor — that's expected.**

- [ ] SwiftPM package + `.app` assembly script
- [ ] Helper lifecycle: spawn `wyze-bridge`, **reap orphans on restart** (V4 §4.4)
- [ ] LaunchAgent, fullscreen, App Nap + sudden termination disabled
- [ ] One tile playing
- [ ] Crash recovery; display sleep/wake

**Exit:** appliance behaviour validated independent of the media layer.

## Phase 5 — Real media layer (V4 Gate 6)

- [ ] `CameraStreamSource` protocol (V4 §6.5)
- [ ] `RTSPStreamSource`: `DESCRIBE`/`SETUP`/`PLAY`/keepalive, TCP interleaved
- [ ] RTP depacketization + **FU-A reassembly** ← most likely source of subtle bugs
- [ ] SPS/PPS → `CMVideoFormatDescription`; AVCC-length-prefixed `CMBlockBuffer`
- [ ] Feed `AVSampleBufferDisplayLayer`
- [ ] **Measure** sub-second glass-to-glass; verify zero-copy in Instruments

## Phase 6 — Wall + resilience (V4 Gate 7)

- [ ] Grid layouts 1×1 / 2×2 / 3×2 / 4×2 / 3×3
- [ ] Fullscreen, keyboard + remote nav, focus indicator
- [ ] Per-camera reconnect with capped backoff
- [ ] Stall detection (10s no frame progress ⇒ rebuild layer); surface stall counts
- [ ] `chronic` rendered distinctly from `reconnecting`
- [ ] `cloudDependent` rendered distinctly
- [ ] Full V4 §9.3 failure matrix, including sleep/wake and forced relaunch

## Phase 7 — Burn-in (V4 Gate 8)

- [ ] 72h, zero intervention, no memory growth

---

## Sequencing rationale

Phases 4 and 5 are split so a schedule slip in the RTSP client never blocks validation of appliance behaviour — which is where the acceptance criteria actually live (V4 §7).

Phase 1 needs nothing from anyone and de-risks the single biggest unknown: whether the unsupported `darwin/arm64` build works at all. It runs first.

## Open items

- **Wyze credentials** — blocks Phase 2 onward. The account uses Google Sign-In,
  which the bridge cannot use. `docs/CREDENTIALS.md` has the conversion path:
  forgot-password on the same address, then **authenticator-app** 2FA so the
  TOTP secret can be captured. Phases 4–6 proceed without credentials via the
  synthetic fixture.
- **Camera inventory unknown** — model mix determines transport families (V4 §5.2), whether `gwell-proxy` and ffmpeg are needed at all (V4 §3.3), and which cameras survive an internet outage.
- **macOS 26.1 vs 26.5+** — developing below the PRD's floor; re-verify before production.
- **No Developer ID** — ad-hoc signing for dev; notarization deferred (V4 §3.2).
