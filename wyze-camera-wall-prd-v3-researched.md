# PRD V3 — Wyze Camera Wall for Apple M4 Mac mini (researched build)

**Document version:** 3.0
**Supersedes:** `wyze-camera-wall-prd.md` (V1, Intel N100 / Ubuntu), `wyze-camera-wall-prd-v2-m4-mac-mini.md` (V2, M4 Mac mini)
**Reference platform:** Apple M4 Mac mini, macOS 26.5+
**Status:** Implementation-ready. Architecture verified against upstream sources; exact image tags and env-var spellings still to be confirmed at install time.

V3 keeps V2's product requirements essentially intact. What changes is the *engineering*: V2 was written against an assumed architecture, and several of its assumptions no longer match the upstream projects. This document corrects those, removes work that upstream now does for us, and sharpens the one genuinely hard problem (UDP transport) that V2 treated as a single risk when it is actually two independent risks with different solutions.

---

# 0. What changed from V2, and why

| # | V2 said | Reality | Consequence |
|---|---------|---------|-------------|
| 1 | Wyze Bridge and go2rtc are separate layers; "go2rtc or the go2rtc instance bundled with Wyze Bridge" | The maintained bridge is a **pure-Go rewrite built directly on go2rtc**, ~65 MB image, native arm64 | One container, not two. Delete the go2rtc layer from the architecture. §3 |
| 2 | Wyze credentials are email + password | A **Wyze Developer API ID *and* Key are mandatory**, obtained from the Wyze Developer Console, *in addition to* email/password | Add a pre-flight step to the installer; four secrets, not two. §4 |
| 3 | Silent on ICE candidate advertisement | **`BRIDGE_IP` must be set** or in-browser WebRTC playback fails | Single most likely first-run failure. Promoted to a Gate 2 check. §8 |
| 4 | "UDP/P2P behavior is sensitive to NAT" — one risk, one staged decision gate | There are **two** independent UDP legs: camera→bridge (P2P, genuinely NAT-sensitive) and bridge→browser (go2rtc, and it can be forced to TCP) | The browser leg is removed from the risk surface entirely. The decision gate shrinks to one question. §6 |
| 5 | Docker Desktop is the preferred path, Colima the fallback | Docker Desktop's macOS host networking **requires a signed-in Docker account**, and is reported to disable itself after reboot | An account dependency on an unattended appliance is disqualifying. **Colima becomes the default**, Docker Desktop the dev convenience. §7 |
| 6 | Frontend implements "WebRTC session lifecycle", reconnect, format negotiation | go2rtc ships **`video-rtc.js`**, which already does transport auto-selection, capability matching, and auto-reconnect | Large scope cut. We write stall detection and the wall; we do not write a WebRTC client. §11 |
| 7 | Backend "tracks camera state", "normalizes stream metadata" | Bridge already exposes `/api/health`, `/api/metrics` (JSON), `/metrics.prom`, `/api/snapshot/<cam>` | Backend becomes a thin aggregator + config store. Second large scope cut. §10 |
| 8 | "Internet outage behavior is documented" (left open) | Behaviour is **per-camera-family and knowable in advance**: TUTK/Gwell survive an outage, doorbell-lineage does not | Becomes a camera *selection* criterion, not a test outcome. §5 |
| 9 | Chromium or Chrome; "Safari may be tested" | Safari has no MSE and blocks WebRTC autoplay | Safari is disqualified, not deprioritised. §12 |

Everything in V2 not listed above still stands.

---

# 1. Executive summary

A dedicated M4 Mac mini, wired to a 4K television over HDMI, boots unattended into a Chromium kiosk showing 4–8 Wyze cameras in a grid. It recovers from camera, stream, browser, container, runtime, reboot and power-loss failures without an operator. It is a **live monitoring appliance, not an NVR**.

The machine stays on macOS. The split is:

```text
┌─────────────────────────────────────────────────────────┐
│ M4 MAC MINI                                             │
│                                                         │
│  PRESENTATION — native macOS, no container              │
│  ┌───────────────────────────────────────────────────┐  │
│  │ Chromium kiosk (launchd-supervised)               │  │
│  │ Camera Wall SPA · video-rtc.js · VideoToolbox     │  │
│  └───────────────────────┬───────────────────────────┘  │
│                          │ 127.0.0.1 / LAN              │
│  RUNTIME — Colima (Virtualization.framework, arm64)     │
│  ┌───────────────────────▼───────────────────────────┐  │
│  │ camera-wall-api   thin: config + health aggregate │  │
│  ├───────────────────────────────────────────────────┤  │
│  │ docker-wyze-bridge (Go, embeds go2rtc)            │  │
│  │   TUTK P2P · gwell-proxy · Wyze-KVS WebRTC        │  │
│  │   out: WebRTC / RTSP / HLS / snapshots            │  │
│  └───────────────────────┬───────────────────────────┘  │
└──────────────────────────┼──────────────────────────────┘
                           │ LAN (UDP P2P)
                     Wyze Cameras
                           │ HDMI
                           ▼
                        4K TV
```

Two containers. One VM. One browser. No Swift application in V1.

---

# 2. Reference hardware

```text
Apple Mac mini, M4
16 GB unified memory
256 GB SSD (sufficient — live view only, no recording)
Gigabit Ethernet — wired, not Wi-Fi
HDMI → 4K TV @ 60 Hz
```

Cameras may remain on Wi-Fi. A UPS is recommended, not required.

Memory note: Colima must be given an explicit allocation (4 GB is ample for two containers). Left at default it may be undersized or oversized; on a 16 GB machine sharing with Chromium decoding eight 4K-ish streams, pin it.

---

# 3. Component inventory

This is the "which repos" answer, and it is the part V2 got materially wrong.

## 3.1 Streaming layer — `IDisposable/docker-wyze-bridge`

```text
GitHub:     https://github.com/IDisposable/docker-wyze-bridge
Docker Hub: idisposablegithub365/wyze-bridge
GHCR:       ghcr.io/idisposable/docker-wyze-bridge
```

Both registries carry the same image under the same tags. **Prefer GHCR** — no Docker Hub pull-rate limiting and no registry authentication, both of which are liabilities on an appliance that pulls after a power event.

History matters here, because the ecosystem is littered with stale instructions:

- `mrlt8/docker-wyze-bridge` — the original Python implementation. Effectively dormant; most tutorials and most forum posts still describe it.
- `IDisposable/docker-wyze-bridge` — the maintained continuation. It is **not** a patch fork. It is a **complete rewrite in Go, built on top of go2rtc**, with no Python, no vendored binary SDKs, and no C beyond the `ffmpeg` used for snapshots and recording. Image is roughly 65 MB.

Consequences for this project:

- **go2rtc is inside the bridge.** Do not deploy `alexxit/go2rtc` alongside it. V2's three-layer diagram collapses to two.
- **arm64 is first-class.** The project advertises Apple Silicon support explicitly. No `linux/amd64` emulation anywhere in production.
- `go2rtc.yaml` is exposed in the `/config` volume, so go2rtc is directly tunable when needed (see §6.2).
- If migrating any configuration from `mrlt8` examples, the project ships a `MIGRATION.md` with an env-var rename table. Assume every environment variable you find in an old tutorial needs checking.

**Do not run `edge`, `latest`, or branch builds in production.** Develop on `latest`, then pin a validated tag, record the digest, and keep the prior known-good tag available for rollback.

## 3.2 Presentation layer — `AlexxIT/go2rtc` (`video-rtc.js` only)

```text
https://github.com/AlexxIT/go2rtc  → www/video-rtc.js, www/video-stream.js
```

We consume go2rtc as a **server via the bridge** and as a **browser player via its `video-rtc.js` custom element**. We do not run it as a container. See §11.

## 3.3 Container runtime — Colima

```text
https://github.com/abiosoft/colima
vmType: vz   (Apple Virtualization.framework)
```

Default choice, see §7.

## 3.4 Application layer — this repository

```text
camera-wall-api   Node.js + TypeScript + Fastify   (multi-arch build, arm64 in prod)
camera-wall-ui    React + TypeScript + Vite + CSS Grid
```

## 3.5 Explicitly not used in V1

`alexxit/go2rtc` standalone · Frigate · MediaMTX · any Wyze RTSP firmware flash · any Swift/AppKit application.

---

# 4. Wyze account and credentials

**The bridge requires four values, not two.** V2 listed the API ID and key among "secrets" without stating they are mandatory or where they come from; this reliably blocks a first install.

```text
WYZE_EMAIL      account email
WYZE_PASSWORD   account password
WYZE_API_ID     from the Wyze Developer Console
WYZE_API_KEY    from the Wyze Developer Console
```

The API ID and key are issued at `https://developer-api-console.wyze.com/#/apikey/view`. Obtaining them is a **manual, human, pre-flight step** — the installer cannot do it. `macos/install.sh` must detect their absence and stop with that URL rather than failing later inside the container with an opaque auth error.

Operational recommendations:

- Use a **dedicated Wyze account** that owns (or is shared into) only the cameras on this wall. Avoid running the appliance on the owner's primary personal account.
- Wyze accounts are subject to rate limiting on cloud API calls. The bridge surfaces cloud API call statistics on `/metrics` — watch this during burn-in.
- Store all four in `.env`, `chmod 600`, `.gitignore`'d from the first commit. Never in `docker-compose.yml`.

---

# 5. Camera transport matrix — read before buying or assigning cameras

The bridge speaks **three different protocols** depending on camera model. They have materially different reliability and offline behaviour, and this determines which cameras belong on a monitoring wall.

| Family | How it connects | Media path | Survives internet outage? |
|---|---|---|---|
| **TUTK** — most of the fleet | go2rtc's built-in `wyze://` source, direct LAN P2P | Camera → bridge, direct UDP on LAN | **Yes**, once paired. Effectively zero internet bandwidth. |
| **Gwell / IoTVideo** — Window Cam (`GW_WC`), OG (`GW_GC1`/`GW_GC2`) when flipped via `MODEL_OVERRIDES` | `gwell-proxy` sidecar, LAN-direct UDP. On by default (`GWELL_ENABLED=false` to disable); only spawns when such a model is discovered | Camera → bridge, direct UDP on LAN | **Yes**, once paired. |
| **WebRTC / AWS-KVS** — doorbell lineage (Doorbell Pro, Doorbell Duo) | go2rtc dials Wyze's `wyze-mars-webcsrv.wyzecam.com` signaling server per session | Signaling via Wyze cloud; media may relay through Wyze's AWS TURN if a direct path can't be negotiated | **No.** Requires internet *every session* to fetch the signaling URL. |

## 5.1 Requirements this generates

1. **Prefer TUTK cameras for the wall.** They are the only family that is simultaneously LAN-local, internet-independent, and free of a per-session cloud handshake.
2. **Doorbell-lineage cameras are permitted but must be flagged.** A doorbell tile is expected to go offline during an internet outage. This is not a bug and must not trigger the recovery escalation path. Mark such cameras `cloudDependent: true` in configuration and render the offline state differently.
3. If a camera's LAN IP is not reported by the Wyze cloud, pin it: `GWELL_LAN_IPS=DEVICEID=IP,...` (matched on the camera's MAC) so `gwell-proxy` locks LAN-direct instead of falling back to relay. **Relay is a silent performance cliff** — it will look like "working but slow" rather than a failure.
4. The bridge auto-falls-back from TUTK to WebRTC after a streak of chronic errors. On an appliance we want deterministic transports, so: either disable the auto-fallback with `TUTK_FALLBACK_THRESHOLD=0`, or pin the outcome explicitly with `MODEL_OVERRIDES=<MODEL>:is_webrtc=true`. **Record the chosen transport per camera in the deployment notes** — a camera that silently changes transport changes its outage behaviour.

## 5.2 Internet-outage acceptance test (replaces V2's open item)

| Camera family | Expected during outage |
|---|---|
| TUTK | Stream continues uninterrupted |
| Gwell | Stream continues uninterrupted |
| Doorbell / KVS | Existing session may continue; **new sessions fail** until connectivity returns; tile shows a distinct "cloud unavailable" state |

Bridge-wide: token refresh and some camera commands eventually require the cloud. A multi-day outage will degrade the bridge regardless of camera family. Out of scope for V1 beyond documenting it.

---

# 6. The two UDP problems — V2's central conflation

V2 §12–§19 treats "Wyze UDP/P2P is NAT-sensitive" as one risk resolved by one staged networking decision. There are two legs, they fail for different reasons, and only one of them is actually hard.

```text
   Wyze Camera ──────[ LEG A: UDP P2P ]─────► Bridge ──────[ LEG B: WebRTC ]─────► Chromium
   (on LAN, Wi-Fi)                          (in container)                       (on macOS host)
        genuinely NAT-sensitive                              solvable by fiat
```

## 6.1 Leg A — camera → bridge. The real problem.

TUTK and Gwell establish direct UDP P2P sessions with the camera. Under Docker's bridged networking on macOS, the camera's **UDP return path** is dropped by NAT: the outbound packet leaves, the reply never arrives. Upstream's own compose example carries this comment against `network_mode: host` — *"Uncomment for TUTK / doorbell users hit by Docker bridge NAT dropping the camera's UDP return path."*

This is the one thing that decides the container runtime. It is settled in §7.

## 6.2 Leg B — bridge → browser. Not a problem; make it not a problem.

The browser is **on the same physical machine** as the bridge. There is no NAT traversal worth attempting and no reason to negotiate UDP at all. go2rtc supports a fixed TCP listener:

```yaml
# /config/go2rtc.yaml
webrtc:
  listen: ":8555/tcp"        # fixed TCP, no per-connection UDP ports
```

and the browser player can be pinned to it:

```text
mode=webrtc/tcp
```

**Requirement:** the production wall pins Leg B to `webrtc/tcp`. This removes UDP port publishing, ICE candidate filtering, and Docker interface candidate pollution from the browser leg permanently, on every runtime, in every network mode.

Do not add `stun:` candidates or `ice_servers` for Leg B. Those exist for reaching go2rtc across the public internet, which this appliance explicitly never does (§19). Adding them only slows ICE negotiation with candidates that can never win.

Loopback throughput is not a constraint: eight cameras at ~4 Mbps is ~32 Mbps over a local TCP socket.

## 6.3 Net effect

V2's three-stage networking gate collapses. **Leg B is decided by configuration. Only Leg A requires testing**, and §7 makes it a single choice rather than an escalation ladder.

---

# 7. Container runtime — Colima is the default

## 7.1 Why not Docker Desktop

V2 §16 asked the implementer to "verify whether the installed Docker Desktop version requires an authenticated Docker Desktop session for host-networking functionality," and said that if so, move to the VM fallback.

That question resolves against Docker Desktop:

- macOS host networking arrived in Docker Desktop 4.34.0 and is **gated behind being signed in to a Docker account**.
- Users report host networking disabling itself after reboot with *"Host networking has been disabled because you are not signed in"* — including while signed in.
- Docker Desktop's host networking operates at **Layer 4**. It is a userspace proxy, not a shared network namespace. UDP is forwarded, but it is not equivalent to Linux host mode and cannot be assumed to preserve P2P return paths.

An unattended appliance that must survive an unsupervised power-loss reboot cannot depend on a vendor account session staying valid. V2 already named this "an undesirable appliance dependency" — the research confirms it is real, so we act on it now instead of discovering it at Gate 3.

## 7.2 Colima, bridged

```yaml
# ~/.colima/default/colima.yaml
vmType: vz                 # Apple Virtualization.framework
cpu: 4
memory: 4                  # GiB — pin explicitly
disk: 40
network:
  address: true
  mode: bridged
  interface: en0           # the wired Ethernet interface
```

A bridged Colima VM gets a **real LAN IP on the same L2 segment as the cameras**, and inside it Docker Engine's host networking is ordinary Linux host networking. Leg A becomes a solved problem rather than a tested one. This is exactly the environment every upstream instruction assumes.

Cost: one VM boot on startup, and the bridge is reachable at the VM's LAN IP rather than `127.0.0.1`. Both are handled in §8 and §13.

## 7.3 Docker Desktop remains supported for development

Developer machines may use Docker Desktop with bridged networking and doorbell/KVS cameras (Leg A is cloud-signaled there, so NAT is not in play). It is not the production target. The **selected production runtime and network mode must be recorded in the deployment notes.**

## 7.4 Runtime supervision

Colima must start before the browser needs it, without a human opening Terminal:

```text
com.camerawall.runtime.plist   LaunchAgent → colima start; poll until Docker socket responds
com.camerawall.kiosk.plist     LaunchAgent → poll backend health, then exec Chromium
```

Keep `restart: unless-stopped` on both containers so Docker Engine restores them after a VM restart.

---

# 8. Compose reference

Bind-mounted config, four secrets from `.env`, no `ports:` block because host networking inside the VM already exposes them.

```yaml
services:
  wyze-bridge:
    image: ghcr.io/idisposable/docker-wyze-bridge:<validated-tag>
    restart: unless-stopped
    network_mode: host          # Linux host mode inside the Colima VM — Leg A
    volumes:
      - ./config:/config        # bridge state + go2rtc.yaml
      - ./media:/media          # snapshots (recordings only if ever enabled)
    env_file: [.env]
    environment:
      - BRIDGE_IP=${BRIDGE_IP}  # REQUIRED for in-browser WebRTC — see below
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://127.0.0.1:5080/api/health"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 90s         # camera discovery is slow on first boot

  camera-wall-api:
    build: ./docker
    restart: unless-stopped
    network_mode: host
    volumes:
      - ./config/cameras.json:/app/config/cameras.json
    environment:
      - BRIDGE_URL=http://127.0.0.1:5080
    depends_on:
      wyze-bridge: { condition: service_healthy }
```

## 8.1 `BRIDGE_IP` — the highest-value single line in this document

Upstream marks it *"Required for WebRTC in-browser playback."* It tells the bridge which address to advertise as its ICE candidate. Unset or wrong, the browser negotiates against an unreachable address and every tile fails to start — while the bridge's own web UI and the RTSP endpoint work perfectly, which makes the failure read as a frontend bug.

Under bridged Colima, `BRIDGE_IP` is the **VM's LAN IP**, not `127.0.0.1` and not the Mac's IP. That address must be stable. Either:

- assign a DHCP reservation for the Colima VM's MAC at the router, **or**
- have `macos/install.sh` resolve it at install time and write it into `.env`, and have `diagnostics.sh` assert it still matches.

**This is a Gate 2 exit check, not a Gate 5 discovery.**

## 8.2 Ports

| Port | Purpose |
|---|---|
| 5080/tcp | Bridge WebUI + REST API + snapshots |
| 8554/tcp | RTSP — diagnostics and future NVR |
| 8888/tcp | HLS — fallback only |
| 8889/tcp | WebRTC HTTP (signaling) |
| 8555/tcp | go2rtc WebRTC media, pinned TCP per §6.2 |
| ~~8189/udp~~ | WebRTC ICE — **not published**; Leg B is TCP |

None of these are forwarded at the router. Ever. (§19)

---

# 9. Stream endpoints

| Purpose | URL |
|---|---|
| WebRTC (production playback) | `http://BRIDGE_IP:8889/<camera_name>` via `video-rtc.js`, `mode=webrtc/tcp` |
| Snapshot (JPEG) | `http://BRIDGE_IP:5080/api/snapshot/<camera_name>` |
| RTSP (diagnostics / future Frigate) | `rtsp://BRIDGE_IP:8554/<camera_name>` |
| HLS (fallback) | `http://BRIDGE_IP:8888/<camera_name>` |
| Bridge WebUI (admin only) | `http://BRIDGE_IP:5080/` |

**Use the snapshot endpoint as the tile poster frame.** A grid of eight tiles negotiating WebRTC simultaneously has a visible dead interval; a JPEG poster fills it, and a stale-but-recent frame reads far better on a television than a black rectangle. It also doubles as a cheap independent liveness probe that does not require a media session.

If `STREAM_AUTH=viewer:secret` is set, every consumer must carry the credential. Enable it if the LAN is not trusted; note it is a per-stream credential, not a login.

---

# 10. Application layer — deliberately thin

The bridge already provides the observability V2 asked the backend to build:

| Bridge endpoint | Provides |
|---|---|
| `/api/health` | `{status, version, uptime, config_errors, issues}` — `status` flips to `degraded` when `issues` is non-empty |
| `/api/metrics` | Full snapshot as JSON: per-camera table, Wyze cloud API call stats, storage footprint, recent events |
| `/metrics.prom` | Prometheus exposition, `wyze_bridge_` prefix, labelled by camera/protocol/endpoint, unauthenticated |
| `/metrics` | Human-readable HTML dashboard, auto-refreshing |

So `camera-wall-api` **does not track camera state**. It:

1. Serves `config/cameras.json` — display name, order, enabled, aspect mode, audio, `cloudDependent` flag.
2. Persists administrator edits to that file.
3. Proxies and *merges* bridge health with wall config into one normalized payload for the UI.
4. Serves the built SPA.
5. Exposes reconnect/restart actions.

```text
GET  /api/health                     wall + bridge, merged
GET  /api/cameras                    normalized Camera[] — config joined to live bridge state
GET  /api/cameras/:id
PUT  /api/cameras/:id                rename / reorder / enable / aspect / audio
POST /api/cameras/:id/reconnect
POST /api/system/restart-streams
```

The normalized model is the abstraction boundary that keeps Wyze out of the UI (§20):

```typescript
interface Camera {
  id: string
  name: string
  streamName: string                 // bridge-side name; never rendered
  status: "online" | "connecting" | "offline"
  transport: "tutk" | "gwell" | "webrtc-kvs"
  cloudDependent: boolean            // true ⇒ outage-offline is expected, not an alarm
  enabled: boolean
  order: number
  aspect: "cover" | "contain"
  audio: boolean
}
```

**No Wyze-specific field, name, or protocol may appear above this interface.**

Also expose Prometheus scraping as an explicit non-goal-but-free: `/metrics.prom` is already there and unauthenticated, so a future Grafana instance needs no work from us. Do not build a metrics pipeline in V1.

---

# 11. Frontend — do not write a WebRTC client

V2 §21 assigned the frontend "WebRTC session lifecycle", "automatic reconnect", and format negotiation. go2rtc ships `www/video-rtc.js`, a dependency-free custom element that already provides:

- WebRTC over UDP **or TCP**, plus MSE, HLS, MP4 and MJPEG over WebSocket
- **automatic transport selection** from stream codecs, browser capability and network conditions, priority `WebRTC > MSE > HLS > MJPEG`
- **automatic reconnection**
- automatic stop when the page or browser is inactive
- automatic stop when the player leaves the viewport

It targets ES2019 and the project explicitly recommends ES2017 for React + TypeScript consumers. Wrap it in a React component; do not reimplement it.

## 11.1 Two default behaviours must be disabled

`video-rtc.js` is built for dashboards, where pausing hidden video saves bandwidth. **On a camera wall both power-saving behaviours are defects:**

| Behaviour | Why it breaks a wall |
|---|---|
| Stop while page/browser inactive | A kiosk that loses focus — a launchd relaunch, a display sleep event, a transient overlay — silently stops every stream and returns to a wall of frozen frames |
| Stop while outside viewport | A 3×3 grid on a TV can place tiles fractionally outside the intersection root; a 9-camera layout can silently stop feeding its bottom row |

**Requirement:** disable both in the wrapper, and add a Gate 7 test that leaves the wall running through a display-sleep/wake cycle and a launchd-forced browser relaunch, confirming all tiles resume live.

## 11.2 Playback configuration

```text
mode=webrtc/tcp        pinned per §6.2 — no UDP negotiation on the browser leg
muted                  always in grid; §14
poster                 /api/snapshot/<name>
```

## 11.3 Layouts

```text
1 camera → 1×1 · 4 → 2×2 · 6 → 3×2 · 8 → 4×2 · 9 → 3×3
```

Auto-select from the enabled count; administrator override available. Must render correctly at 3840×2160 @ 60 Hz and 1920×1080 @ 60 Hz.

---

# 12. Browser

**Chromium or Google Chrome. Safari is disqualified for the kiosk**, on two independent grounds documented upstream:

- Safari does not support MSE for this pipeline — it has no fallback if WebRTC fails.
- **WebRTC autoplay does not work in Safari.** An appliance that requires a click to start video fails its core requirement.

Desktop Chrome handles H264 and H265 over both WebRTC and MSE, giving a real fallback path.

Validate at Gate 6 and after every browser update: kiosk startup, muted autoplay, WebRTC, **hardware-accelerated decode** (verify on `chrome://gpu`, do not assume), fullscreen, and eight simultaneous feeds.

```bash
open -a "Google Chrome" --args \
  --kiosk \
  --no-first-run \
  --disable-session-crashed-bubble \
  --autoplay-policy=no-user-gesture-required \
  --user-data-dir=/Users/CameraWall/.camera-wall-chrome \
  http://127.0.0.1:5081
```

A dedicated `--user-data-dir` matters: it isolates the kiosk profile so a crashed session, a stale profile lock, or a restore prompt cannot block an unattended relaunch. Validate exact flags against the installed version — Chrome removes flags without notice, which is why §17 requires re-validation after browser updates.

---

# 13. Startup sequencing

Health-gated, never fixed sleeps:

```text
AC power restored
  → Mac auto-powers on (System Settings → Energy → Start up when power is connected → Always)
  → CameraWall auto-login (requires FileVault OFF — §15)
  → com.camerawall.runtime  : colima start → poll Docker socket
  → docker compose up -d    : wyze-bridge → healthcheck → camera-wall-api
  → com.camerawall.kiosk    : poll /api/health → exec Chromium
  → wall appears
```

`start_period: 90s` on the bridge healthcheck is deliberate — first-boot camera discovery is slow, and a tighter window causes restart loops that look like a broken bridge.

If the browser wins the race anyway, the SPA must render **"Connecting to camera service…"** and retry with backoff. It must never render a browser error page. Both LaunchAgents need throttled restart to avoid crash loops.

---

# 14. Resilience

## 14.1 Per-camera reconnect

Independent state machine per tile. Capped exponential backoff `1 → 2 → 5 → 10 → 20 → 30s`. **A failing camera never restarts another camera's session.**

## 14.2 Stall detection — the part we do have to write

`video-rtc.js` reconnects on *connection* failure. It does not detect a stream that is connected and frozen. This is the single most important piece of custom frontend logic in the project.

Detect via one or more of: decoded frame count (`requestVideoFrameCallback` is the cleanest signal), WebRTC inbound byte counters, playback-time progression, ICE/connection state.

```text
No frame progress for 10s
  → tear down the player instance
  → construct a new one
  → resume
```

Threshold 10s default, configurable. Count stalls per camera and surface the count — a camera that recovers thirty times an hour is failing, and a naive UI shows it as green.

## 14.3 Failure recovery matrix

| Failure | Recovered by | Visible state |
|---|---|---|
| One camera offline | Per-tile backoff | That tile only |
| Frozen but connected stream | §14.2 stall detector | Brief reconnect |
| Wi-Fi camera drop | Per-tile backoff | Reconnecting |
| Mac Ethernet drop | All tiles reconnect; UI stays live | Reconnecting |
| Internet outage | TUTK/Gwell unaffected; KVS tiles offline **by design** | Distinct cloud-unavailable state |
| Bridge container crash | `restart: unless-stopped` | Degraded, then recovers |
| API container crash | `restart: unless-stopped` | Wall reconnects |
| Chromium crash | `com.camerawall.kiosk` relaunch | Momentary |
| Colima VM crash | `com.camerawall.runtime` restart → Docker → containers | Extended reconnect |
| macOS reboot | Auto-login → full §13 chain | Full recovery |
| AC power loss | Auto-power-on → §13 chain | Full recovery |

---

# 15. macOS appliance configuration

## 15.1 Dedicated account

`CameraWall` — **standard user, not administrator**. No iCloud, no mail, no browser sync, no personal files, no unrelated apps. Administration happens from a separate admin account.

## 15.2 FileVault

FileVault and unattended auto-login are mutually exclusive.

```text
Unattended recovery required  →  FileVault OFF, auto-login ON     ← production
FileVault ON                  →  auto-login unavailable, operator must unlock after every power loss
```

**This tradeoff must be explicitly accepted and recorded**, not defaulted into. Compensating controls: non-admin appliance account, no personal data at rest, LAN-only exposure, `chmod 600 .env`, restricted physical access.

## 15.3 Power and sleep

- Energy → **Start up when power is connected → Always**
- System sleep disabled on AC; display sleep disabled; screen saver off; lock screen must not replace the wall
- HDMI stays active; verify Wake-on-LAN behaviour doesn't interfere
- Configure the **television** not to auto-power-off on an idle input

## 15.4 Update policy

Automatic macOS major-version installs disabled. Updates applied in maintenance windows only. **After any macOS, Colima, Docker, or Chrome update, re-run Gate 3 (Leg A), Gate 4 (eight streams), and the browser validation in §12.**

---

# 16. Repository layout

```text
camera-wall/
├── docker-compose.yml
├── .env.example                # 4 Wyze secrets + BRIDGE_IP, all placeholders
├── .gitignore                  # .env from the first commit
├── README.md
├── app/
│   ├── frontend/               # React + TS + Vite; video-rtc.js wrapper
│   └── backend/                # Fastify + TS
├── config/
│   ├── cameras.json            # wall config — the only file admins edit
│   └── go2rtc.yaml             # webrtc: listen: ":8555/tcp"
├── docker/Dockerfile           # camera-wall-api, multi-arch, arm64 in prod
├── macos/
│   ├── install.sh
│   ├── configure-power.sh
│   ├── configure-kiosk.sh
│   ├── diagnostics.sh
│   └── launchd/
│       ├── com.camerawall.runtime.plist
│       └── com.camerawall.kiosk.plist
├── docs/
│   ├── INSTALL-MAC.md
│   ├── NETWORKING.md           # Leg A vs Leg B; selected runtime recorded here
│   ├── CAMERAS.md              # per-camera transport + cloudDependent
│   ├── TROUBLESHOOTING.md
│   └── RECOVERY.md
└── tests/
```

## 16.1 Installer

```bash
cp .env.example .env      # then add the four Wyze values
./macos/install.sh
```

The installer must, in order:

1. Assert Apple Silicon and a supported macOS version.
2. **Assert all four Wyze credentials are present**; if not, stop and print the Developer Console URL (§4).
3. Install/verify Colima; write the bridged VM config; start it.
4. Resolve the VM's LAN IP and **write `BRIDGE_IP` into `.env`** (§8.1).
5. Assert all pulled images are `linux/arm64`.
6. `docker compose up -d`; wait on the bridge healthcheck.
7. Enumerate discovered cameras and **report each one's transport family** (§5).
8. Verify Leg A: sustained streams, no repeating UDP return-path errors in bridge logs.
9. Verify Leg B: WebRTC playback in a browser against `BRIDGE_IP`.
10. Install Chrome if absent; install both LaunchAgents.
11. Apply and verify power-restore and sleep settings.
12. End-to-end test; print a summary with the transport per camera.

Idempotent wherever practical.

## 16.2 Diagnostics

`./macos/diagnostics.sh` — Mac model, macOS version, arch, RAM, disk, Ethernet status, Mac LAN IP, **Colima VM LAN IP vs `BRIDGE_IP` (assert equal)**, runtime status, container arch, container status, bridge version, `/api/health`, camera list with transport and `cloudDependent`, per-camera health, Leg B WebRTC test, browser process, display resolution, launchd status, power-restore setting, stall counts. **Secrets redacted.**

---

# 17. Build gates

Sequential. Do not proceed on a failed gate.

| Gate | Exit criterion |
|---|---|
| **1 — Platform** | M4 detected, arm64, HDMI 4K60, Ethernet up, macOS version confirmed, power-restore verified by pulling the plug |
| **2 — Bridge** | arm64 image; **all four credentials authenticate**; cameras discovered; **`BRIDGE_IP` set and verified**; one stream over WebRTC and RTSP |
| **3 — Leg A** | Colima bridged; sustained P2P for every camera; **transport family recorded per camera**; no repeating UDP return-path errors |
| **4 — Eight streams** | All target cameras concurrent for 24h. **No substantial frontend work before this passes.** |
| **5 — Wall UI** | Grid, layouts, fullscreen, status, keyboard/remote navigation |
| **6 — Kiosk** | launchd chain, auto-login, muted autoplay, **hardware decode confirmed on `chrome://gpu`** |
| **7 — Resilience** | Full §14.3 matrix simulated, including §11.1 sleep/wake and forced-relaunch tests |
| **8 — Burn-in** | 72h, zero manual intervention |

---

# 18. Acceptance criteria

## Platform
- [ ] Runs on M4 Mac mini, all containers `linux/arm64`, no emulation
- [ ] 4K60 HDMI output; UI also correct at 1080p60
- [ ] Dedicated non-admin `CameraWall` account
- [ ] Sleep/screen saver never interrupt the wall
- [ ] Runtime, containers and browser all start unattended
- [ ] Returns to the wall after reboot with no operator action
- [ ] Returns to the wall after AC power loss with no operator action

## Streaming
- [ ] Production runtime and network mode explicitly selected and recorded
- [ ] `BRIDGE_IP` correct and stable across a VM restart
- [ ] Leg B pinned to `webrtc/tcp`; no UDP ports published for playback
- [ ] Eight cameras stable for 24h
- [ ] Transport family recorded per camera; no unplanned transport changes during burn-in
- [ ] Ethernet reconnect, router restart, camera Wi-Fi drop all recover unattended
- [ ] Internet-outage behaviour matches §5.2 per family

## Interface
- [ ] 2×2, 3×2, 4×2, 3×3 layouts all correct
- [ ] Fullscreen and back-to-grid work by keyboard and remote
- [ ] Focus indicator legible from television viewing distance
- [ ] Names and offline state unambiguous
- [ ] Grid always muted; only fullscreen may unmute
- [ ] Cloud-dependent cameras render a distinct offline state

## Reliability
- [ ] Individual camera failure isolated
- [ ] Frozen streams detected within ~10s and recovered
- [ ] Stall counts surfaced, not hidden behind a green dot
- [ ] Streams survive display sleep/wake and a forced browser relaunch (§11.1)
- [ ] 72h burn-in, zero intervention, no progressive memory growth
- [ ] No unnecessary transcoding — bridge CPU stays flat under load

## Security
- [ ] No secrets in git; `.env` is `chmod 600` and gitignored
- [ ] No router port-forward, no DMZ, no public exposure of any port in §8.2
- [ ] `CameraWall` is non-admin
- [ ] FileVault tradeoff explicitly accepted and recorded

---

# 19. Non-goals for V1

Native Swift app · iOS/Android apps · cloud hosting · remote internet viewing · continuous recording · AI/person/face/plate detection · multi-site · multi-tenant · billing · HomeKit · Prometheus/Grafana pipeline (the endpoint is free; the pipeline is not V1) · public TURN/STUN for Leg B.

**Remote access, when it comes, is a VPN (Tailscale / WireGuard) or an authenticated reverse proxy — never a port-forward.** Upstream states this plainly and so do we.

---

# 20. Future expansion

The architecture accommodates, without replacing the wall:

```text
Frigate            consume the bridge's RTSP (§9) as a second subscriber
NVR recording      bridge supports RECORD_ALL / RECORD_CMD via ffmpeg -c copy — no transcode
Detection/zones    downstream of Frigate
Remote access      VPN
Multiple TVs       additional kiosk hosts against the same bridge
Other vendors      Reolink · UniFi Protect · Amcrest · Hikvision · generic ONVIF/RTSP
```

Two properties make all of this cheap, and both must be preserved:

1. **The bridge is a multi-protocol fan-out.** RTSP already exists alongside WebRTC. Frigate attaches as another RTSP subscriber with no change to the wall.
2. **The `Camera` interface (§10) is the abstraction boundary.** Any camera reachable over RTSP becomes a wall tile by adding a go2rtc stream and a `cameras.json` entry.

Recording, if ever enabled, must move to external storage — never the boot SSD.

---

# 21. Development principle

Unchanged from V1 §53 and V2 §55:

> Turn it on. Cameras appear. Leave it running.

The operator's mental model is a CCTV monitor. Colima, Docker, ICE candidates, TUTK, KVS and launchd must never surface in normal operation. Every one of them is an implementation detail that the appliance is responsible for hiding — and for recovering from on its own.

---

# Appendix A — Environment variables

| Variable | Required | Purpose |
|---|---|---|
| `WYZE_EMAIL` | ✅ | Account email |
| `WYZE_PASSWORD` | ✅ | Account password |
| `WYZE_API_ID` | ✅ | Wyze Developer Console |
| `WYZE_API_KEY` | ✅ | Wyze Developer Console |
| `BRIDGE_IP` | ✅ | ICE candidate address. Colima VM LAN IP. §8.1 |
| `STREAM_AUTH` | optional | `user:pass` on stream endpoints |
| `GWELL_ENABLED` | optional | Default on; `false` to disable the sidecar |
| `GWELL_LAN_IPS` | optional | `DEVICEID=IP,...` to force LAN-direct over relay |
| `MODEL_OVERRIDES` | optional | e.g. `HL_CAM4:is_webrtc=true` to pin transport |
| `TUTK_FALLBACK_THRESHOLD` | optional | `0` disables automatic TUTK→WebRTC fallback |
| `RECORD_ALL` | ❌ V1 | Recording is a non-goal |
| `MQTT_HOST` | ❌ V1 | No Home Assistant integration in V1 |

Verify every spelling against the installed release's `MIGRATION.md` — the Go rewrite renamed variables from the Python bridge, and most tutorials online still show the old names.

---

# Appendix B — Sources

- [IDisposable/docker-wyze-bridge](https://github.com/IDisposable/docker-wyze-bridge) — maintained Go rewrite; README, ports, env vars, camera transport families, API surface
- [idisposablegithub365/wyze-bridge](https://hub.docker.com/r/idisposablegithub365/wyze-bridge) — Docker Hub mirror
- [mrlt8/docker-wyze-bridge](https://github.com/mrlt8/docker-wyze-bridge) — original Python implementation, largely dormant
- [AlexxIT/go2rtc](https://github.com/AlexxIT/go2rtc) — streaming engine; codec support matrix
- [go2rtc www/README.md](https://github.com/AlexxIT/go2rtc/blob/master/www/README.md) — `video-rtc.js` JavaScript API and behaviours
- [go2rtc internal/webrtc/README.md](https://github.com/AlexxIT/go2rtc/blob/master/internal/webrtc/README.md) — WebRTC listener, TCP mode, candidates
- [Wyze Developer Console](https://developer-api-console.wyze.com/#/apikey/view) — API ID and key
- [docker/for-mac#7391](https://github.com/docker/for-mac/issues/7391) — host networking disabled when not signed in
- [Docker Desktop Mac networking](https://docs.docker.com/desktop/mac/networking/) — host networking availability and Layer-4 behaviour
- [abiosoft/colima](https://github.com/abiosoft/colima) — `vz` VM type, bridged networking
