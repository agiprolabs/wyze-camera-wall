# PRD V4 — Wyze Camera Wall, native macOS appliance (no Docker)

**Document version:** 4.0
**Supersedes:** V3 (`wyze-camera-wall-prd-v3-researched.md`), V2, V1
**Reference platform:** Apple M4 Mac mini, macOS 26.5+
**Delivery:** a single signed `.app` bundle + one LaunchAgent. No Docker, no VM, no container runtime.
**Status:** Implementation-ready. Build provenance verified against upstream source; the native build is an unsupported configuration we own (§14).

V4 makes two pivots against V3. Both were enabled by reading the upstream build rather than the upstream docs.

1. **The streaming daemon runs natively.** `IDisposable/docker-wyze-bridge` compiles with `CGO_ENABLED=0` and has no Linux-specific dependency. It is a Go program that happens to ship in a container. Building it for `darwin/arm64` removes Docker, Colima, the VM, host-networking mode, and — critically — the camera↔bridge NAT problem that drove V3's entire runtime decision.
2. **The display layer is a native Swift app, not a browser.** Chromium's WebRTC path was a workaround for being unable to reach the media pipeline directly. Natively we can hand H.264 to VideoToolbox and let Core Animation composite the grid on the GPU.

Together these delete roughly a third of V3 — not by descoping, but because the problems stop existing.

---

# 0. What changed from V3, and why

| # | V3 said | V4 says | Why |
|---|---|---|---|
| 1 | Bridge runs in a container under Colima | **Bridge runs as a native `darwin/arm64` binary** | `CGO_ENABLED=0`; deps are paho-MQTT, zerolog, yaml.v3, go-sunrise, gorilla/websocket, `golang.org/x/*`. Nothing Linux-bound. §3 |
| 2 | Colima bridged VM is the production runtime (V3 §7) | **No container runtime at all** | The VM existed only to give the bridge a real LAN presence. A native process already has one. |
| 3 | Leg A (camera→bridge UDP P2P) is the central risk, gated by staged network testing (V3 §6.1, Gate 3) | **Leg A does not exist** | There is no container NAT to traverse. The daemon binds the Mac's own interfaces. |
| 4 | `BRIDGE_IP` is the highest-risk config line (V3 §8.1) | **`BRIDGE_IP` is not needed for the wall** | It exists to advertise an ICE candidate to a *browser*. There is no browser. Set it only if you want the bridge's own WebUI usable from another machine. |
| 5 | Chromium kiosk + `video-rtc.js` + WebRTC (V3 §11–12) | **SwiftUI + `AVSampleBufferDisplayLayer` + VideoToolbox, fed by RTSP over loopback** | Zero-copy decode→display; the compositor draws the grid. §6 |
| 6 | Disable `video-rtc.js` stop-when-hidden / stop-when-offscreen defects (V3 §11.1) | **Defects don't exist**; native app owns its own lifecycle | No browser power-saving heuristics to fight. |
| 7 | Kiosk flags, autoplay policy, profile locks, `--user-data-dir` (V3 §12) | **Gone** | A native app is fullscreen because we say so. |
| 8 | `camera-wall-api` container serving config + aggregating health (V3 §10) | **Folded into the Swift app** | One less process. The app reads `cameras.json` and polls the bridge's `/api/health` directly. |
| 9 | Background Wyze login left implicit | **`WYZE_TOTP_KEY` + persisted state file** | Unattended auth on a 2FA account, surviving reboots. §4 |

**Carried forward from V3 unchanged, and still authoritative:** the camera transport matrix and internet-outage behaviour (V3 §5), the four mandatory Wyze credentials (V3 §4), FileVault / auto-login / power-restore / sleep policy (V3 §15), the `Camera` abstraction boundary (V3 §10), and the no-transcoding principle (V3 §19–20).

---

# 1. Architecture

```text
┌───────────────────────────────────────────────────────────────┐
│ M4 MAC MINI — macOS, no containers                            │
│                                                               │
│  CameraWall.app                    (LaunchAgent, fullscreen)  │
│  ┌─────────────────────────────────────────────────────────┐  │
│  │ SwiftUI shell · grid · fullscreen · remote/keyboard     │  │
│  │ RTSP client → VideoToolbox → AVSampleBufferDisplayLayer │  │
│  │ stall detection · config store · health polling         │  │
│  └────────────────────────┬────────────────────────────────┘  │
│                           │ rtsp://127.0.0.1:8554/<cam>       │
│  Contents/Helpers/        │ http://127.0.0.1:5080/api/*       │
│  ┌────────────────────────▼────────────────────────────────┐  │
│  │ wyze-bridge      (Go, darwin/arm64, port 5080)          │  │
│  │   auth · discovery · camera state machines · WebUI      │  │
│  │   └── spawns go2rtc  (darwin/arm64, 1984/8554/8888/8889)│  │
│  │         wyze:// TUTK P2P · webrtc: Wyze-KVS · rtsp:     │  │
│  │   └── spawns gwell-proxy  (only if an OG camera exists) │  │
│  └────────────────────────┬────────────────────────────────┘  │
└───────────────────────────┼───────────────────────────────────┘
                            │ LAN — direct UDP P2P, no NAT
                      Wyze Cameras
                            │ HDMI
                            ▼
                          4K TV
```

One app. Three bundled helper binaries. Zero containers.

---

# 2. Component inventory and build provenance

| Component | Source | How obtained |
|---|---|---|
| `wyze-bridge` | [IDisposable/docker-wyze-bridge](https://github.com/IDisposable/docker-wyze-bridge) v4.5.0, Go 1.26.4 | `go build` from source, `GOOS=darwin GOARCH=arm64` |
| `gwell-proxy` | same repo, `./cmd/gwell-proxy` | same; bundle only if OG cameras are present |
| `go2rtc` | [AlexxIT/go2rtc](https://github.com/AlexxIT/go2rtc) v1.9.14 | prebuilt `go2rtc_mac_arm64.zip` from the release |
| `ffmpeg` | Homebrew or a vendored static arm64 build | §3.3 — optional |
| `CameraWall.app` | this repository | Swift 6 / SwiftUI, Xcode |

## 2.1 Why the native build is sound

The upstream Dockerfile compiles both Go binaries with **`CGO_ENABLED=0`** — no C linkage, so the toolchain retargets cleanly. The full dependency set is:

```text
direct:   paho.mqtt.golang · go-isatty · go-sunrise · zerolog · yaml.v3
indirect: gorilla/websocket · go-colorable · golang.org/x/{net,sync,sys}
```

Every one is cross-platform pure Go. There are no build-constrained `*_linux.go` files in the paths we build, no syscall packages beyond `golang.org/x/sys`, and no vendored SDK. The only Linux-ness in the project is the *image*, not the *program*.

go2rtc publishes `go2rtc_mac_arm64` as a first-class release artifact, and the bridge already treats go2rtc as an external managed subprocess (`go2rtc Manager — subprocess, skeletal YAML, AddStream API`), so swapping the Linux binary for the macOS one is a file substitution, not a code change.

---

# 3. Native build — a mechanical translation of the Dockerfile

Upstream's Dockerfile does exactly four things. Each has a one-line macOS equivalent.

| Dockerfile stage | macOS equivalent |
|---|---|
| fetch `go2rtc_linux_${ARCH}` @ `GO2RTC_VERSION` | fetch `go2rtc_mac_arm64` at the **same pinned version** |
| fetch `www/video-rtc.js` @ same version → `internal/webui/static/` | same — still needed by the bridge's own WebUI, which we keep for admin/diagnostics |
| `CGO_ENABLED=0 GOOS=linux go build -o wyze-bridge ./cmd/wyze-bridge` and `-o gwell-proxy ./cmd/gwell-proxy` | `CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build ...` |
| `apk add ca-certificates tzdata ffmpeg` | macOS ships CA roots and tzdata; ffmpeg per §3.3 |

**`GO2RTC_VERSION` must be read from the Dockerfile at build time, never hardcoded in our scripts.** It is currently `1.9.14`. Drifting from the version the bridge was built and tested against is the most likely way to break a native build silently.

## 3.1 Build script requirement

`scripts/build-helpers.sh` must:

1. Clone/checkout the bridge at a **pinned tag** (not `main`).
2. Parse `GO2RTC_VERSION` out of `docker/Dockerfile`.
3. Download `go2rtc_mac_arm64` and `video-rtc.js` at that version; verify checksums.
4. `go build` both binaries for `darwin/arm64`.
5. Verify each output with `file` and `lipo -archs` (must be `arm64`; **fail the build on `x86_64`** — a Rosetta-emulated daemon would silently miss the entire point).
6. Stage everything into `CameraWall.app/Contents/Helpers/`.
7. Record bridge tag, go2rtc version, and all checksums into `Contents/Resources/build-provenance.json`, surfaced by diagnostics.

Idempotent, and runnable offline once sources are cached.

## 3.2 Code signing and notarization

All three helpers are unsigned binaries pulled from the internet — Gatekeeper will block them.

- Sign each helper with the same Developer ID as the app, **hardened runtime enabled**.
- The app spawns helpers as child processes, so they inherit its sandbox posture; do **not** sandbox the app in V1 — the daemon needs arbitrary outbound UDP to the LAN and inbound P2P return traffic.
- Notarize and staple the whole bundle. An appliance that trips a Gatekeeper prompt after an OS update has failed its unattended requirement.
- If distribution stays personal, an ad-hoc signature plus a documented `spctl` exception is acceptable, but **record which path was chosen** — it changes the update procedure.

## 3.3 ffmpeg — optional, and usually skippable

Upstream's own Dockerfile comment states ffmpeg is used for exactly two things: go2rtc's JPEG snapshot endpoint, and the gwell-proxy sidecar (which spawns one ffmpeg per OG camera to RTSP-push into go2rtc).

| You have | ffmpeg needed? |
|---|---|
| TUTK cameras only, no snapshots | **No.** Omit it. |
| Want snapshot poster frames (§6.4) | Yes |
| Any OG / Gwell camera (`GW_GC1`/`GC2`/`GW_WC`) | Yes — `gwell-proxy` requires it |

Prefer a **vendored static arm64 ffmpeg inside the bundle** over a Homebrew dependency. A `brew upgrade` on an appliance should not be able to change the video path, and `/opt/homebrew` may not exist for the `CameraWall` user.

---

# 4. The daemon — background Wyze login

This is the answer to "log in to Wyze in the background."

## 4.1 Credentials

Four mandatory values (V3 §4 carries unchanged), plus one that makes unattended operation possible:

```text
WYZE_EMAIL       required
WYZE_PASSWORD    required
WYZE_API_ID      required   — Wyze Developer Console
WYZE_API_KEY     required   — Wyze Developer Console
WYZE_TOTP_KEY    required if the account has 2FA   ← the unattended-login enabler
```

`WYZE_TOTP_KEY` is the **TOTP shared secret** from your authenticator app — not a six-digit code. With it the bridge generates codes itself and completes MFA with no human present. Without it, a 2FA account raises an `auth` issue and the wall never comes up after a reboot.

**Store secrets in the macOS Keychain**, not a `.env` file. The app reads them at launch and passes them to the helper via environment. This is strictly better than V3's `chmod 600 .env`: Keychain items are encrypted at rest even with FileVault off (§10.2), which is exactly the compensating control V3 wanted and couldn't have. Keep `.env` support as a documented fallback for headless provisioning only.

## 4.2 State persistence

Auth tokens and camera data persist as JSON at `$STATE_DIR/wyze-bridge.state.json` and survive restarts — so a reboot resumes from a refreshed token rather than a full re-login. Set:

```text
STATE_DIR = ~/Library/Application Support/CameraWall/state
```

This directory holds the state file **and** go2rtc's generated config. Back it up before upgrades; deleting it forces a clean re-auth, which is the first troubleshooting step for auth problems.

## 4.3 Health and failure surfacing

The bridge raises named issues, and `/api/health` flips to `degraded` when any are set:

| Issue | Meaning | App behaviour |
|---|---|---|
| `auth` | Login/refresh failed — bad credentials, MFA without `WYZE_TOTP_KEY`, or Wyze cloud down | Persistent banner. **Do not** silently retry forever with no visible state. |
| `config` | Bad `RECORD_PATH` / `SNAPSHOT_PATH` / `RECORD_CMD` template | Banner; non-fatal for live view |
| `camera/chronic/<cam>` | ≥10 consecutive connect failures; camera parked behind a 5-minute backoff | Tile shows a distinct *chronic* state, not plain "reconnecting" |

The chronic state matters: a camera in 5-minute backoff looks identical to a camera reconnecting normally, and on a wall that difference is the whole diagnosis.

## 4.4 Supervision

```text
~/Library/LaunchAgents/com.camerawall.app.plist
  RunAtLoad         true
  KeepAlive         true (with throttle)
  StandardOut/Err   ~/Library/Logs/CameraWall/
```

**One LaunchAgent, not three.** The app owns the helper lifecycle: it spawns `wyze-bridge`, which itself spawns `go2rtc` and (conditionally) `gwell-proxy`. launchd supervises only the app. If the app dies, launchd restarts it; on restart it must reap orphaned helpers from the prior run before spawning new ones — otherwise port 5080/8554 bind failures look like a broken bridge.

A LaunchAgent (not a LaunchDaemon) is correct: the app needs the logged-in graphical session for HDMI output.

---

# 5. What disappears — and the one thing that doesn't

## 5.1 Deleted from the risk surface

V3 §6 identified two UDP legs. Native deployment resolves both, permanently:

| V3 concern | V4 status |
|---|---|
| Leg A: camera→bridge UDP P2P dropped by Docker bridge NAT | **Gone.** No NAT. The daemon binds the Mac's real interfaces; the camera's return path is an ordinary LAN packet. |
| Leg B: bridge→browser WebRTC, pinned to TCP as a workaround | **Gone.** No browser, no WebRTC, no ICE, no SDP. |
| Colima VM, `vmType: vz`, bridged `en0`, VM memory sizing | **Gone.** |
| Docker Desktop host-networking account dependency | **Gone.** |
| `BRIDGE_IP` stability / DHCP reservation for the VM | **Gone** for the wall; optional for remote WebUI access. |
| V3 Gate 3 (staged network validation) | **Deleted.** Renumbered in §12. |

## 5.2 Not deleted

**Camera transport behaviour is unchanged** (V3 §5) and remains the dominant operational variable:

- **TUTK** — direct LAN P2P. Survives an internet outage. Prefer these.
- **Gwell / OG** — LAN-direct via `gwell-proxy` (+ffmpeg). Survives an outage. Pin LAN IPs with `GWELL_LAN_IPS=DEVICEID=IP,...` to prevent a silent fall back to cloud relay.
- **Doorbell lineage (KVS WebRTC)** — dials Wyze's signaling server **every session**. Does *not* survive an outage. Mark `cloudDependent: true`; its tile going dark during an outage is correct behaviour and must not escalate.

Going native removes container networking as a variable. It does not make Wyze's cloud-signaled cameras local.

---

# 6. Display layer — the M4-optimized pipeline

## 6.1 Why not a browser

Chromium for eight tiles means eight `RTCPeerConnection`s, ICE negotiation per tile, Skia compositing, and multi-GB residency — plus autoplay policy, kiosk flags, profile locks and the `video-rtc.js` power-saving defects V3 §11.1 had to defend against. All of that is overhead for reaching a decoder we can address directly.

## 6.2 The pipeline

```text
go2rtc RTSP (loopback, H.264 passthrough)
   → RTSP/RTP client            (Swift)
   → CMSampleBuffer             (H.264 NALs + CMFormatDescription from SPS/PPS)
   → AVSampleBufferDisplayLayer (VideoToolbox decode → IOSurface-backed CVPixelBuffer)
   → CALayer grid               (Core Animation composites on GPU)
   → HDMI
```

Properties that matter on an M4:

- **Zero-copy decode→display.** VideoToolbox decodes into IOSurface; Core Animation samples it directly. Frames never round-trip through CPU memory.
- **The compositor draws the grid**, not JavaScript or Skia. Eight layers is a trivial scene.
- **No negotiation.** RTSP `DESCRIBE`/`SETUP`/`PLAY` over loopback TCP replaces ICE/DTLS/SDP entirely.
- **We own the lifecycle** — display sleep/wake, fullscreen, and app focus are ours to handle, not heuristics to defeat.

Expect a few hundred MB resident versus multiple GB, and sub-second glass-to-glass where the camera permits.

## 6.3 Transport choice

Consume go2rtc's **RTSP output over loopback, forced to TCP interleaved** (`rtsp://127.0.0.1:8554/<cam>`). Loopback TCP has no loss and no MTU concerns, and interleaved RTP removes UDP socket management entirely. Bandwidth is a non-issue: 8 × ~4 Mbps ≈ 32 Mbps over a local socket.

**Do not enable transcoding.** go2rtc passes Wyze H.264 through untouched; VideoToolbox consumes it natively. Sustained daemon CPU means something is transcoding — investigate rather than accept.

*Audio note:* Wyze TUTK delivers PCM `s16be`. It is not H.264-adjacent and needs separate handling — decode it in the app for the fullscreen-unmute case (§9). Upstream transcodes it to AAC only for MP4 recording, because mp4 rejects `s16be` under `-c copy`; that path is a V1 non-goal.

## 6.4 Poster frames

Query `http://127.0.0.1:5080/api/snapshot/<cam>` for the latest frame and render it as the tile poster while the RTSP session establishes. A grid of eight tiles connecting at once has a visible dead interval, and a recent still reads far better on a television than a black rectangle. It also doubles as a liveness probe that needs no media session. *(Requires ffmpeg — §3.3.)*

## 6.5 The one real cost

**AVFoundation cannot play RTSP.** `AVPlayer` has no RTSP support on macOS, so the RTSP/RTP-H.264 client is ours to write: `DESCRIBE`/`SETUP`/`PLAY`/keepalive, RTP depacketization, FU-A fragment reassembly, SPS/PPS → `CMVideoFormatDescription`, and AVCC-length-prefixed `CMBlockBuffer` construction. Bounded and well-specified — roughly 1,000–1,500 lines of Swift — but it is genuinely the project's hardest module and must be scheduled as such (§12, Gate 4).

Isolate it behind a protocol so the scaffolding transport (§7) and the production transport are interchangeable:

```swift
protocol CameraStreamSource {
    func start(into layer: AVSampleBufferDisplayLayer) async throws
    func stop()
    var frameProgress: AsyncStream<FrameTick> { get }   // drives stall detection (§9.2)
}
```

---

# 7. Build order — never blocked on the hard part

Each step is independently valuable and independently verifiable.

**Step 1 — Native daemon (≈1 day).** Build the helpers, run under launchd, authenticate with TOTP, discover cameras, confirm streams with `ffplay -fflags nobuffer -flags low_delay rtsp://127.0.0.1:8554/<cam>`. Docker is gone at the end of this step, and the whole NAT question is answered by construction.

**Step 2 — App shell, one tile, cheap transport (≈1 day).** `AVPlayer` + `AVPlayerLayer` against go2rtc's **HLS** endpoint (`http://127.0.0.1:8888/<cam>`). AVFoundation plays HLS natively, so this is ~50 lines and no custom media code. Validates the app bundle, helper spawning, launchd supervision, fullscreen, and crash recovery. **Latency will be poor — that is expected and acceptable; this is scaffolding.**

**Step 3 — Real media layer.** Implement `RTSPStreamSource` behind the §6.5 protocol and swap it in. Latency drops to sub-second. The app shell does not change.

**Step 4 — Grid, resilience, burn-in.** Layouts, stall detection, failure matrix, 72 hours.

Steps 2 and 3 are deliberately separated so that a schedule slip in the RTSP client never blocks validation of the appliance behaviour — which is where the acceptance criteria actually live.

---

# 8. App bundle layout

```text
CameraWall.app/
└── Contents/
    ├── Info.plist                    LSUIElement=false; no App Nap; no sudden termination
    ├── MacOS/CameraWall              Swift app
    ├── Helpers/
    │   ├── wyze-bridge               darwin/arm64, signed
    │   ├── go2rtc                    darwin/arm64, signed
    │   ├── gwell-proxy               darwin/arm64, signed (only if OG cameras)
    │   └── ffmpeg                    static arm64, signed (optional — §3.3)
    └── Resources/
        ├── cameras.default.json
        └── build-provenance.json     bridge tag, go2rtc version, checksums
```

Runtime state lives outside the bundle so it survives app updates:

```text
~/Library/Application Support/CameraWall/
    state/                            STATE_DIR — wyze-bridge.state.json + go2rtc config
    cameras.json                      wall config; the only file an admin edits
    media/snapshots/                  SNAPSHOT_PATH (if enabled)
~/Library/Logs/CameraWall/
```

**Disable App Nap and sudden termination explicitly.** macOS will otherwise throttle a long-running foreground-idle app, and a throttled decoder on a camera wall presents as mysterious frame stutter.

---

# 9. Resilience

## 9.1 Per-camera reconnect

Independent state machine per tile; capped exponential backoff `1 → 2 → 5 → 10 → 20 → 30s`. A failing camera never restarts another camera's session. Distinguish **reconnecting** from **chronic** (§4.3) — they look the same and mean very different things.

## 9.2 Stall detection

The bridge reconnects the *camera* leg; the RTSP client reconnects on *socket* failure. Neither detects a session that is connected and frozen. This remains the most important piece of custom logic, and native makes it cleaner than V3's browser heuristics:

- `AVSampleBufferDisplayLayer` exposes decode/enqueue state directly
- The `frameProgress` stream (§6.5) ticks on every successfully enqueued frame

```text
No frame progress for 10s
  → tear down the CameraStreamSource
  → discard and rebuild the display layer
  → resume
```

Threshold 10s, configurable. **Count stalls per camera and surface the count.** A camera recovering thirty times an hour is failing, and a naive UI paints it green.

## 9.3 Failure recovery matrix

| Failure | Recovered by | Visible state |
|---|---|---|
| One camera offline | Per-tile backoff | That tile only |
| Frozen but connected | §9.2 stall detector | Brief reconnect |
| Camera in chronic backoff | Bridge 5-min retry | Distinct chronic state |
| Wi-Fi camera drop | Per-tile backoff | Reconnecting |
| Ethernet drop | All tiles reconnect; UI stays live | Reconnecting |
| Internet outage | TUTK/Gwell unaffected; KVS tiles offline **by design** | Distinct cloud-unavailable state |
| `go2rtc` crash | Bridge respawns its subprocess | Brief all-tile reconnect |
| `wyze-bridge` crash | App respawns helper | All-tile reconnect |
| App crash | launchd `KeepAlive`; **reap orphaned helpers first** (§4.4) | Momentary |
| Display sleep/wake | App-owned lifecycle; must resume all tiles | Momentary |
| macOS reboot | Auto-login → LaunchAgent → app → helpers | Full recovery |
| AC power loss | Auto-power-on → above chain | Full recovery |

Display sleep/wake is called out deliberately: it was the exact scenario where V3's browser silently froze every tile, and it is now our responsibility to get right rather than a framework behaviour to suppress.

---

# 10. macOS appliance configuration

## 10.1 Dedicated account

`CameraWall` — standard user, **not** administrator. No iCloud, no mail, no browser sync, no personal files. Administration from a separate admin account. (V3 §15.1.)

## 10.2 FileVault

FileVault and unattended auto-login remain mutually exclusive:

```text
Unattended recovery required → FileVault OFF, auto-login ON     ← production
FileVault ON                 → operator must unlock after every power loss
```

The tradeoff must be **explicitly accepted and recorded**, not defaulted into. V4 improves the compensating controls materially: with secrets in the Keychain (§4.1) rather than a plaintext `.env`, the highest-value data on the disk is encrypted at rest even with FileVault off.

## 10.3 Power, sleep, display

- Energy → **Start up when power is connected → Always**
- System sleep disabled on AC; display sleep disabled; screen saver off; lock screen must not replace the wall
- HDMI stays active; verify Wake-on-LAN doesn't interfere
- Configure the **television** not to auto-power-off on an idle input
- App declares no-App-Nap / no-sudden-termination (§8)

## 10.4 Update policy

Automatic macOS major-version installs disabled; updates in maintenance windows only.

**After any macOS update, re-run Gate 5 and Gate 7** — VideoToolbox, `AVSampleBufferDisplayLayer` and Gatekeeper are all OS surface we depend on directly. This is a *higher* re-validation burden than V3's browser path in exchange for a much lower steady-state one, and it is the deliberate trade.

---

# 11. Repository layout

```text
camera-wall/
├── README.md
├── .gitignore
├── CameraWall.xcodeproj/
├── Sources/CameraWall/
│   ├── App/                    entry point, launchd integration, helper lifecycle
│   ├── Media/
│   │   ├── CameraStreamSource.swift    protocol — §6.5
│   │   ├── RTSPStreamSource.swift      production
│   │   ├── HLSStreamSource.swift       Step-2 scaffolding
│   │   └── RTSP/                       DESCRIBE/SETUP/PLAY, RTP, FU-A, SPS/PPS
│   ├── Wall/                   grid, layouts, fullscreen, focus, remote input
│   ├── Bridge/                 helper supervision, /api/health polling, issue mapping
│   └── Config/                 cameras.json, Keychain access
├── scripts/
│   ├── build-helpers.sh        §3.1
│   ├── sign-and-notarize.sh    §3.2
│   ├── install.sh
│   └── diagnostics.sh
├── launchd/com.camerawall.app.plist
└── docs/
    ├── INSTALL-MAC.md
    ├── CAMERAS.md              per-camera transport + cloudDependent
    ├── UPSTREAM.md             §14 — pinned versions, patches, sync procedure
    ├── TROUBLESHOOTING.md
    └── RECOVERY.md
```

## 11.1 Installer

`./scripts/install.sh` must: assert Apple Silicon and macOS version → **prompt for the four Wyze credentials + TOTP secret and store them in the Keychain**, stopping with the Developer Console URL if absent → build/verify helpers (§3.1) → verify all binaries are arm64 → install the app and LaunchAgent → start and wait for `/api/health` → **enumerate cameras and report each one's transport family** → apply and verify power/sleep settings → end-to-end test. Idempotent.

## 11.2 Diagnostics

`./scripts/diagnostics.sh` — Mac model, macOS version, arch, RAM, disk, Ethernet, LAN IP, **helper versions and checksums from `build-provenance.json`**, `lipo -archs` on each helper, helper PIDs and parentage, `/api/health` plus active issues, camera list with transport and `cloudDependent`, per-camera stall counts, RTSP reachability per camera, display resolution and refresh, launchd status, power-restore setting, App Nap status, Gatekeeper/notarization status. **Secrets redacted.**

---

# 12. Build gates

V3's Gate 3 (staged network validation) is deleted — §5.1. Renumbered:

| Gate | Exit criterion |
|---|---|
| **1 — Platform** | M4, arm64, HDMI 4K60, Ethernet, macOS version, power-restore verified by pulling the plug |
| **2 — Native helpers** | All three binaries build `darwin/arm64`, pass `lipo -archs`, signed and launch. Provenance recorded. |
| **3 — Background auth** | Bridge authenticates unattended **including TOTP**; state persists across a reboot; cameras discovered; **transport family recorded per camera** |
| **4 — Eight streams** | All target cameras concurrent for 24h, verified via `ffplay` on loopback RTSP. **No substantial app work before this passes.** |
| **5 — App shell** | Step 2 scaffolding: one tile, launchd supervision, fullscreen, crash recovery, sleep/wake |
| **6 — Media layer** | RTSP + VideoToolbox; **sub-second latency measured, not assumed**; hardware decode confirmed (VideoToolbox in Instruments, zero-copy path verified) |
| **7 — Wall + resilience** | Layouts, fullscreen, remote nav, stall detection, full §9.3 matrix simulated |
| **8 — Burn-in** | 72h, zero manual intervention |

---

# 13. Acceptance criteria

## Platform
- [ ] Runs on M4 Mac mini with **no Docker, no VM, no container runtime installed**
- [ ] All helper binaries are native `arm64` — no Rosetta anywhere
- [ ] App and helpers signed; no Gatekeeper prompt on a clean boot
- [ ] 4K60 HDMI; UI also correct at 1080p60
- [ ] Dedicated non-admin `CameraWall` account
- [ ] App Nap and sudden termination disabled
- [ ] Sleep/screen saver never interrupt the wall
- [ ] Returns to the wall after reboot with no operator action
- [ ] Returns to the wall after AC power loss with no operator action

## Background authentication
- [ ] Bridge authenticates with **no human present**, on a 2FA account, via `WYZE_TOTP_KEY`
- [ ] Secrets in Keychain; no plaintext credentials on disk
- [ ] State file persists across reboot; no full re-login required
- [ ] `auth` / `config` / `chronic` issues each surface distinctly in the UI

## Streaming
- [ ] Eight cameras stable for 24h
- [ ] Transport family recorded per camera; no unplanned transport change during burn-in
- [ ] **Sub-second glass-to-glass measured** on at least one TUTK camera
- [ ] VideoToolbox hardware decode confirmed; zero-copy path verified in Instruments
- [ ] No transcoding — daemon CPU flat under load
- [ ] Ethernet reconnect, router restart, camera Wi-Fi drop all recover unattended
- [ ] Internet-outage behaviour matches transport family (V3 §5.2)

## Interface
- [ ] 2×2, 3×2, 4×2, 3×3 layouts correct
- [ ] Fullscreen and back-to-grid by keyboard and remote
- [ ] Focus indicator legible from television viewing distance
- [ ] Grid always muted; only fullscreen may unmute
- [ ] Cloud-dependent and chronic cameras each render distinctly

## Reliability
- [ ] Individual camera failure isolated
- [ ] Frozen streams detected within ~10s and recovered
- [ ] Stall counts surfaced, not hidden behind a green dot
- [ ] **Streams resume correctly through a display sleep/wake cycle**
- [ ] Orphaned helpers reaped on app restart; no port-bind failures
- [ ] 72h burn-in, zero intervention, no progressive memory growth

---

# 14. Risk: we own an unsupported build

**This is the one real cost of going native, and it must be managed deliberately.**

Upstream publishes `linux/amd64` and `linux/arm64` images only. `darwin/arm64` is not a configuration they build, test, or support. Nothing in the code prevents it — but nothing guarantees it either.

Mitigations, all mandatory:

1. **Pin the bridge to a tag**, never track `main`. Record it in `build-provenance.json`.
2. **Read `GO2RTC_VERSION` from the Dockerfile** at build time (§3.1). Version skew between bridge and go2rtc is the most likely silent breakage.
3. **`docs/UPSTREAM.md`** records the pinned tag, the go2rtc version, any local patches, and the procedure for syncing a new upstream release.
4. **Re-run Gates 2, 3 and 4 on every upstream bump.** Treat a bridge upgrade as a platform change, not a dependency bump.
5. **Keep the previous known-good helper set** in the bundle history for rollback.
6. If a future upstream release introduces a genuine Linux dependency, the fallback is V3's containerized design — which is why V3 stays in the repository rather than being deleted.

Secondary risks:

- **No upstream support channel** for macOS-specific issues. Reproduce on Linux before reporting anything.
- **We now depend directly on OS media APIs.** VideoToolbox or `AVSampleBufferDisplayLayer` behaviour changes land on us at every macOS update (§10.4).
- **The RTSP client is ours** (§6.5). It is the most likely source of subtle bugs — malformed FU-A reassembly presents as intermittent corruption, not a clean failure. Budget for it.

---

# 15. Non-goals and future

**V1 non-goals:** iOS/Android apps · cloud hosting · remote internet viewing · continuous recording · AI/person/face/plate detection · multi-site · multi-tenant · billing · HomeKit · MQTT/Home Assistant integration · Prometheus pipeline · App Sandbox.

Remote access, when it comes, is a **VPN (Tailscale / WireGuard) or an authenticated reverse proxy — never a port-forward.** No bridge port is exposed at the router. Ever.

**Future, accommodated without redesign:**

```text
Frigate            attaches as another RTSP subscriber on 8554
NVR recording      bridge supports RECORD_ALL / RECORD_CMD (ffmpeg -c:v copy)
Remote access      VPN
Multiple TVs       additional Macs running the app against one bridge
Other vendors      any ONVIF/RTSP camera becomes a tile via a go2rtc stream + cameras.json entry
```

Two properties make this cheap and must be preserved: **the bridge is a multi-protocol fan-out** (RTSP already coexists with WebRTC and HLS), and **the `Camera` abstraction** (V3 §10) keeps Wyze out of the UI. Anything reachable over RTSP is a tile.

Recording, if ever enabled, moves to external storage — never the boot SSD.

---

# 16. Development principle

Unchanged since V1:

> Turn it on. Cameras appear. Leave it running.

V4 gets closer to it than any previous revision, because there is less to hide. No container runtime, no VM, no browser, no kiosk shell — one signed app and one LaunchAgent. TUTK, KVS, VideoToolbox, RTP reassembly and launchd must never surface in normal operation.

---

# Appendix A — Environment variables

Passed by the app to `wyze-bridge`; sourced from Keychain.

| Variable | Required | Purpose |
|---|---|---|
| `WYZE_EMAIL` | ✅ | Account email |
| `WYZE_PASSWORD` | ✅ | Account password |
| `WYZE_API_ID` | ✅ | Wyze Developer Console |
| `WYZE_API_KEY` | ✅ | Wyze Developer Console |
| `WYZE_TOTP_KEY` | ✅ if 2FA | TOTP **secret** (not a code) — enables unattended login. §4.1 |
| `STATE_DIR` | ✅ | `~/Library/Application Support/CameraWall/state`. §4.2 |
| `BRIDGE_PORT` | optional | Default 5080 |
| `BRIDGE_IP` | optional | ICE candidate for the bridge's *own* WebUI only — **not needed by the wall**. §0 |
| `BRIDGE_AUTH` / `BRIDGE_USERNAME` / `BRIDGE_PASSWORD` | recommended | Gate the admin WebUI; default is currently no gate |
| `BRIDGE_API_TOKEN` | optional | Bearer token for the REST API |
| `SNAPSHOT_PATH` / `SNAPSHOT_INTERVAL` / `SNAPSHOT_FILE_NAME` | optional | Poster frames. §6.4. Paths use **UTC** strftime |
| `GWELL_ENABLED` | optional | Default on; sidecar spawns only if an OG camera is discovered |
| `GWELL_LAN_IPS` | optional | `DEVICEID=IP,...` — forces LAN-direct instead of cloud relay |
| `MODEL_OVERRIDES` | optional | Pin transport, e.g. `HL_CAM4:is_webrtc=true` |
| `TUTK_FALLBACK_THRESHOLD` | optional | `0` disables automatic TUTK→WebRTC fallback |
| `LOG_LEVEL` | optional | `trace`/`debug`/`info`/`warn`/`error` |
| `RECORD_*`, `MQTT_*` | ❌ V1 | Non-goals |

Names changed in the 4.0 Go rewrite (`WB_IP`→`BRIDGE_IP`, `IMG_DIR`→`SNAPSHOT_PATH`, …). **Verify every variable against the pinned release's `MIGRATION.md`** — most material online still uses the Python bridge's names.

# Appendix B — Local ports (loopback only; none forwarded)

| Port | Service |
|---|---|
| 5080 | Bridge WebUI + REST API + `/api/snapshot` |
| 1984 | go2rtc native UI — diagnostics only |
| 8554 | **RTSP — the production media path** |
| 8888 | HLS — Step-2 scaffolding, then fallback |
| 8889 | WebRTC HTTP — unused by the app |

# Appendix C — Sources

- [IDisposable/docker-wyze-bridge](https://github.com/IDisposable/docker-wyze-bridge) v4.5.0 — `go.mod`, `cmd/`, `docker/Dockerfile` (`CGO_ENABLED=0`, `GO2RTC_VERSION`, ffmpeg rationale), `MIGRATION.md` (env-var renames, `STATE_DIR`, TOTP, state file)
- [AlexxIT/go2rtc](https://github.com/AlexxIT/go2rtc) v1.9.14 — `go2rtc_mac_arm64.zip` release artifact; RTSP/HLS outputs; low-latency client guidance
- [Wyze Developer Console](https://developer-api-console.wyze.com/#/apikey/view) — API ID and key
- Apple: VideoToolbox, `AVSampleBufferDisplayLayer`, Core Animation, launchd, Keychain Services, notarization
