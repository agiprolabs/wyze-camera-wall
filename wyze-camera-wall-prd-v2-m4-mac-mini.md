# PRD V2 — Wyze Camera Wall for Apple M4 Mac mini

**Document version:** 2.0  
**Reference platform:** Apple M4 Mac mini  
**Primary use case:** Dedicated 24/7 local multi-camera Wyze monitoring appliance  
**Target camera count:** 4–8 simultaneous cameras, expandable to 9+  
**Primary display:** 4K television over HDMI  
**Primary operating system:** macOS 26.5 or later  
**Primary architecture:** Native macOS presentation layer + ARM64 containerized streaming/application layer

---

## 1. Executive Summary

Build a dedicated camera-wall appliance using an Apple M4 Mac mini connected directly to a television over HDMI.

The system will display multiple Wyze camera feeds simultaneously with low latency, automatically recover from camera and application failures, and return to the camera wall without operator intervention after normal restart or power loss.

The M4 Mac mini will remain on macOS rather than being converted to a Linux-only machine.

The architecture will deliberately separate the system into three layers:

```text
┌──────────────────────────────────────────────┐
│ PRESENTATION LAYER — native macOS            │
│                                              │
│ Chromium / Chrome kiosk                      │
│ Hardware video decode                        │
│ HDMI display                                 │
└──────────────────────┬───────────────────────┘
                       │ localhost / LAN
                       ▼
┌──────────────────────────────────────────────┐
│ APPLICATION LAYER — ARM64 container          │
│                                              │
│ Camera Wall API                              │
│ Configuration                               │
│ Camera health                               │
│ Frontend static assets                       │
│ Monitoring endpoints                         │
└──────────────────────┬───────────────────────┘
                       │
                       ▼
┌──────────────────────────────────────────────┐
│ STREAMING LAYER — ARM64 container            │
│                                              │
│ Wyze Bridge                                  │
│ go2rtc                                       │
│ WebRTC                                       │
│ RTSP                                         │
│ HLS                                          │
└──────────────────────┬───────────────────────┘
                       │
                       ▼
                   Wyze Cameras
```

The browser will run directly on macOS rather than inside a container.

Wyze Bridge and application infrastructure will be containerized.

A native Swift/macOS application is explicitly not required for V1.

---

# 2. Architectural Decisions

## 2.1 Reference Hardware

The reference production machine is:

```text
Apple Mac mini
M4
16 GB unified memory
256 GB SSD minimum
Gigabit Ethernet
HDMI
Apple Silicon / ARM64
```

The base M4 configuration is sufficient for the camera-wall use case if continuous video recording is not enabled.

More storage is not required for the initial live-view-only system.

---

## 2.2 Hybrid Rather Than Fully Containerized

The system must use a hybrid architecture.

### Containerize

- Wyze Bridge
- go2rtc or the go2rtc instance bundled with Wyze Bridge
- Camera Wall API
- Camera configuration service
- Health monitoring endpoints
- Static frontend assets if convenient

### Run natively on macOS

- Chromium / Google Chrome
- HDMI display output
- macOS login session
- kiosk watchdog via `launchd`

Do not containerize the browser.

---

## 2.3 Why the Browser Runs Natively

Running Chromium natively provides direct access to:

- macOS graphics stack
- Apple hardware video decoding
- native HDMI display handling
- WebRTC implementation
- full-screen presentation
- keyboard / remote events

This avoids container display forwarding, X11/VNC plumbing, GPU pass-through complexity, and unnecessary video virtualization.

---

## 2.4 No Native Swift Application for V1

Do not build a Swift/AppKit/SwiftUI application for the initial release.

The camera wall should be implemented as a web application using:

```text
React
TypeScript
WebRTC
CSS Grid
```

A native macOS application may be considered later if the system becomes a packaged commercial product.

---

# 3. Product Objectives

The system must:

1. Display 4–8 Wyze cameras simultaneously.
2. Support 4K television output.
3. Prioritize WebRTC for low-latency viewing.
4. Operate continuously.
5. Recover individual failed streams automatically.
6. Recover from browser crashes automatically.
7. Recover from container failures automatically.
8. Recover after Mac restart.
9. Recover after power loss.
10. Require no keyboard or mouse during normal operation.
11. Avoid unnecessary video transcoding.
12. Use native ARM64 containers.
13. Remain accessible only on the local network by default.
14. Allow future integration with non-Wyze cameras and NVR software.

---

# 4. Target Physical Architecture

```text
                        Internet
                           │
                        Router
                           │
                  ┌────────┴────────┐
                  │                 │
               Ethernet            Wi-Fi
                  │                 │
             M4 Mac mini       Wyze Cameras
                  │
                  │ HDMI
                  ▼
                4K TV
```

The Mac mini must be connected to the network by Ethernet whenever practical.

The Wyze cameras may remain on Wi-Fi.

---

# 5. macOS Requirements

## 5.1 macOS Version

Target:

```text
macOS 26.5 or later
```

Production should use a stable macOS release supported by the installed container runtime.

Automatic operating-system upgrades must not occur unexpectedly during active use.

Security updates may be applied through a controlled maintenance procedure.

---

## 5.2 Dedicated Camera-Wall User

Create a dedicated local macOS account:

```text
CameraWall
```

Requirements:

- Standard user, not administrator.
- No iCloud account required.
- No personal files.
- No email account.
- No browser synchronization.
- No personal credentials.
- No unrelated applications.
- Automatically logs in after boot if unattended recovery is required.

Administrative maintenance should use a separate administrator account.

---

# 6. FileVault Decision

FileVault and unattended auto-login are mutually incompatible for this deployment model.

## Production Requirement

If automatic recovery after a complete power loss is required:

```text
FileVault: OFF
Automatic login: ON
```

This is acceptable only because the Mac mini is being used as a dedicated local appliance.

Security compensation:

- Use a dedicated non-admin CameraWall account.
- Store no personal documents.
- Restrict the application to the LAN.
- Protect configuration permissions.
- Do not expose camera services to the public Internet.
- Restrict physical access to the Mac mini where practical.

## Alternative Secure Mode

If FileVault is enabled:

```text
FileVault: ON
Automatic login: unavailable
```

An operator will need to enter credentials after a full reboot.

This mode does not satisfy the unattended power-loss recovery requirement.

---

# 7. Power-Loss Recovery

The Mac mini must automatically power back on after AC power is restored.

On supported 2024-or-newer Mac mini hardware running macOS 26.5 or later, configure:

```text
System Settings
→ Energy
→ Start up when power is connected
→ Always
```

Expected sequence:

```text
Power failure
     ↓
Mac mini powers off
     ↓
Power restored
     ↓
Mac mini starts automatically
     ↓
CameraWall user auto-login
     ↓
Container runtime starts
     ↓
Services start
     ↓
Browser kiosk starts
     ↓
Camera matrix returns
```

A UPS is strongly recommended but not required.

---

# 8. Sleep and Display Behavior

The Mac mini must not automatically sleep during production use.

Configure macOS so that:

- System sleep is disabled while connected to power.
- Display sleep is disabled or managed intentionally.
- Screen saver does not interrupt the dashboard.
- Lock screen does not automatically replace the camera wall.
- HDMI connection remains active.
- Network wake behavior does not interfere with operation.

The television itself should also be configured to avoid unwanted automatic shutdown if the installation requires continuous monitoring.

---

# 9. Container Runtime Strategy

The production design must support two container runtime paths.

## Path A — Docker Desktop

Use Docker Desktop first because it offers the simplest conventional Docker Compose deployment and supports native Apple Silicon containers.

Requirements:

- Install Apple Silicon build.
- Use `linux/arm64` container images.
- Avoid `linux/amd64` emulation unless absolutely required.
- Enable Docker startup with the CameraWall login session.
- Configure container restart policies.
- Validate UDP/P2P behavior before declaring production readiness.

Docker Desktop should be treated as the preferred initial implementation, not an unquestioned production dependency.

---

# 10. ARM64 Requirement

All production containers should run natively as:

```text
linux/arm64
```

Do not intentionally deploy:

```text
linux/amd64
```

through emulation when an ARM64 image exists.

The maintained Wyze Bridge image supports ARM64 and should therefore run natively on Apple Silicon.

Build the Camera Wall backend as a multi-architecture image, including:

```text
linux/arm64
linux/amd64
```

but production on the M4 must use ARM64.

---

# 11. Wyze Bridge

Primary image:

```text
idisposablegithub365/wyze-bridge
```

or the current maintained equivalent at deployment time.

The bridge provides:

- Wyze authentication
- Camera discovery
- Camera stream acquisition
- Web UI
- REST functionality
- RTSP
- HLS
- WebRTC
- go2rtc integration

Exact image version should be pinned after successful production validation.

Example:

```yaml
services:
  wyze-bridge:
    image: idisposablegithub365/wyze-bridge:<validated-version>
    restart: unless-stopped
```

Do not deploy `edge`, development, or floating experimental builds in production.

---

# 12. Container Networking — Critical Validation Area

Wyze camera connectivity can involve UDP/P2P behavior that is sensitive to NAT.

The deployment must therefore use a staged networking validation process.

Do not assume normal Docker bridge networking will work.

Do not assume host networking is required either.

Test each level in sequence.

---

# 13. Networking Validation Stage A — Standard Docker Bridge

Start with normal Docker port publishing.

Example:

```yaml
services:
  wyze-bridge:
    image: idisposablegithub365/wyze-bridge:<validated-version>
    restart: unless-stopped

    ports:
      - "5080:5080"
      - "8554:8554"
      - "8888:8888"
      - "8889:8889"
      - "8189:8189/udp"

    volumes:
      - ./config:/config
      - ./media:/media

    env_file:
      - .env
```

Advantages:

- Simplest configuration.
- Conventional Docker networking.
- Clear port exposure.
- Least platform-specific behavior.

If all cameras establish reliably and remain stable, use this configuration.

---

# 14. Networking Validation Stage B — Docker Desktop Host Networking

If standard bridge networking causes UDP return-path failures, test Docker Desktop host networking.

Requirements:

- Use a current Docker Desktop version supporting host networking.
- Enable host networking in Docker Desktop settings.
- Validate TCP and UDP connectivity.
- Remove the `ports:` block when using host mode.

Example:

```yaml
services:
  wyze-bridge:
    image: idisposablegithub365/wyze-bridge:<validated-version>
    restart: unless-stopped

    network_mode: host

    volumes:
      - ./config:/config
      - ./media:/media

    env_file:
      - .env
```

Important:

Docker Desktop host networking on macOS operates at Layer 4.

It supports TCP and UDP but is not equivalent to a Linux host sharing a physical network namespace.

This configuration must therefore be validated against the actual Wyze camera models.

---

# 15. Docker Desktop UDP Optimization

If available in the installed Docker Desktop version, test:

```text
Settings
→ Resources
→ Network
→ Use kernel networking for UDP
```

Enable only if it improves reliability and does not conflict with the environment.

Record the final setting as part of deployment configuration.

---

# 16. Docker Desktop Operational Dependency

The production deployment must verify whether the installed Docker Desktop version requires an authenticated Docker Desktop session for host-networking functionality.

If reliable host networking depends on remaining signed in to Docker Desktop, this is an undesirable appliance dependency.

In that case, move to the fallback Linux-VM architecture rather than accepting an avoidable cloud/account dependency for local camera operation.

---

# 17. Networking Validation Stage C — Colima / Linux VM Fallback

If Wyze UDP/P2P behavior is unreliable under Docker Desktop, use a lightweight ARM64 Linux VM on the M4.

Preferred fallback:

```text
Colima
macOS Virtualization.framework
ARM64 Linux
Docker Engine
```

Configure the VM with a LAN-reachable network interface.

Preferred networking:

```text
network mode: bridged
interface: en0
network address: enabled
```

Conceptual configuration:

```yaml
vmType: vz

network:
  address: true
  mode: bridged
  interface: en0
```

This gives the streaming layer a more conventional Linux networking environment while keeping the presentation layer native on macOS.

Architecture:

```text
M4 Mac mini
│
├── macOS
│   └── Native Chromium
│
└── ARM64 Linux VM
    └── Docker Engine
        ├── Wyze Bridge
        └── Camera Wall backend
```

The browser continues to run natively on macOS.

Only the backend moves into the Linux VM.

---

# 18. Networking Decision Gate

The implementation agent must select the simplest configuration that passes testing.

Order:

```text
A. Docker bridge networking
         ↓ fail
B. Docker Desktop host networking
         ↓ fail / undesirable dependency
C. Colima bridged ARM64 Linux VM
```

Do not move to the next stage unless the previous stage fails objective stability testing.

The selected production networking mode must be documented.

---

# 19. Network Acceptance Tests

For each candidate networking configuration, test:

- All cameras discover successfully.
- All cameras establish live streams.
- Eight simultaneous streams work.
- Streams survive for 24 hours.
- Camera reconnect works after Wi-Fi interruption.
- Mac Ethernet disconnect/reconnect works.
- Router restart recovery works.
- Internet outage recovery behavior is documented.
- WebRTC ICE negotiation succeeds consistently.
- No repeating UDP return-path failures appear in logs.
- No camera requires manual intervention to reconnect.

---

# 20. Application Layer

Recommended stack:

```text
Node.js
TypeScript
Fastify or Express
React
Vite
```

The backend should:

- Serve application configuration.
- Serve frontend assets.
- Provide health endpoints.
- Track camera state.
- Normalize stream metadata.
- Expose diagnostics.
- Avoid directly implementing Wyze proprietary protocols.

Wyze-specific handling belongs in the bridge.

---

# 21. Frontend Architecture

Recommended:

```text
React
TypeScript
CSS Grid
WebRTC
```

Primary responsibilities:

- Camera grid.
- Fullscreen view.
- WebRTC session lifecycle.
- Per-camera health.
- Frozen-frame detection.
- Automatic reconnect.
- Keyboard navigation.
- Display status.

---

# 22. Browser Choice

Preferred:

```text
Chromium or Google Chrome
```

The implementation must validate:

- WebRTC compatibility.
- H.264 playback.
- 8 simultaneous camera feeds.
- native 4K rendering.
- fullscreen / kiosk behavior.
- automatic playback while muted.
- hardware-accelerated decoding.

Safari may be tested but is not the reference browser.

---

# 23. Browser Kiosk Mode

The browser should launch directly to:

```text
http://127.0.0.1:<camera-wall-port>
```

or the selected Linux VM address if the backend is VM-hosted.

Example concept:

```bash
open -a "Google Chrome" --args \
  --kiosk \
  --no-first-run \
  --disable-session-crashed-bubble \
  --autoplay-policy=no-user-gesture-required \
  http://127.0.0.1:5081
```

The implementation agent must validate exact flags against the installed browser version.

The production system must not expose browser tabs, address bars, or normal desktop UI during routine operation.

---

# 24. Browser Supervision with launchd

Use `launchd` to start and supervise the kiosk process.

Use a per-user LaunchAgent because the browser requires the logged-in graphical session.

Suggested file:

```text
~/Library/LaunchAgents/com.camerawall.kiosk.plist
```

Requirements:

- Start after CameraWall user login.
- Launch kiosk browser.
- Relaunch after abnormal exit.
- Write stdout/stderr logs.
- Avoid rapid crash loops.
- Wait for backend health before opening the dashboard when practical.

Conceptual lifecycle:

```text
User login
   ↓
launchd
   ↓
wait for backend
   ↓
start Chromium
   ↓
Chromium exits unexpectedly
   ↓
launchd restarts Chromium
```

---

# 25. Backend Startup Supervision

Backend containers must use Docker restart policies:

```yaml
restart: unless-stopped
```

If using Colima, a macOS LaunchDaemon or LoginItem/LaunchAgent should ensure Colima starts before the browser attempts to access the application.

The system must not rely on a developer manually opening Terminal.

---

# 26. Startup Dependency Handling

Do not rely on fixed arbitrary delays when a health check can be used.

Preferred:

```text
Mac boots
   ↓
CameraWall login
   ↓
container runtime starts
   ↓
Wyze Bridge health check
   ↓
Camera Wall backend health check
   ↓
browser launches
```

If the browser launches before the backend is ready, the frontend must display:

```text
Connecting to camera service…
```

and retry automatically.

---

# 27. Display Resolution

Primary target:

```text
3840 × 2160 @ 60 Hz
```

Fallback:

```text
1920 × 1080 @ 60 Hz
```

The application must render correctly at both.

---

# 28. Camera Layouts

Required:

```text
1 camera:  1 × 1
4 cameras: 2 × 2
6 cameras: 3 × 2
8 cameras: 4 × 2
9 cameras: 3 × 3
```

The system should automatically select a suitable grid for the number of enabled cameras.

---

# 29. Camera Tile Requirements

Each camera tile must provide:

- Live video.
- Camera name.
- Connection state.
- Reconnecting state.
- Offline state.
- Fullscreen action.
- Independent reconnect lifecycle.
- Frozen-stream recovery.

Optional:

- FPS.
- bitrate.
- latency.
- motion indicator.

---

# 30. Fullscreen Behavior

Selecting a camera expands it to the entire TV.

Controls:

```text
Arrow keys → change selection
Enter      → fullscreen
Escape     → grid
```

Optional fullscreen timeout:

```text
30 seconds
```

Allow the timeout to be disabled.

---

# 31. Audio

Grid mode:

```text
All cameras muted
```

Fullscreen mode:

```text
Selected camera may be unmuted
```

Never play audio from multiple camera tiles simultaneously.

---

# 32. WebRTC Priority

Use WebRTC as the primary presentation protocol.

Fallback order:

```text
WebRTC
  ↓
HLS
```

RTSP remains available for:

- diagnostics
- future NVR integration
- Frigate
- third-party tools

---

# 33. Avoid Video Transcoding

Preferred:

```text
Wyze H.264
   ↓
Bridge / go2rtc
   ↓
WebRTC remux/restream
   ↓
Native Chromium decode
```

Avoid:

```text
Decode
↓
Transcode
↓
Encode
```

unless required for compatibility.

This preserves:

- low latency
- low CPU usage
- low power consumption
- low heat
- stream density

---

# 34. Apple Silicon Video Decode

The presentation layer should rely on native browser hardware acceleration.

The system should verify hardware video decode rather than assuming it.

Acceptance test:

- Eight streams active.
- Browser remains responsive.
- CPU usage remains reasonable.
- No unnecessary software transcoding occurs on the server.

---

# 35. Camera Reconnection

Each camera has an independent reconnect state machine.

Suggested backoff:

```text
1 second
2 seconds
5 seconds
10 seconds
20 seconds
30 seconds maximum
```

A failed camera must never force all cameras to restart.

---

# 36. Frozen-Stream Detection

A stream may remain technically connected while video has frozen.

Detect using one or more:

- WebRTC inbound bytes.
- decoded frame count.
- playback progress.
- video frame callbacks.
- ICE/connection state.

Default stall threshold:

```text
10 seconds
```

Recovery:

```text
Stall detected
    ↓
destroy WebRTC session
    ↓
create new session
    ↓
resume stream
```

---

# 37. Application Health

Provide:

```text
GET /api/health
GET /api/cameras
GET /api/cameras/:id
POST /api/cameras/:id/reconnect
POST /api/system/restart-streams
```

Health response should include:

```json
{
  "status": "healthy",
  "bridge": "healthy",
  "camerasOnline": 8,
  "camerasConfigured": 8
}
```

---

# 38. System Health Dashboard

Administrator view should expose:

```text
Mac uptime
Application uptime
Container runtime status
Bridge status
CPU utilization
Memory utilization
Disk utilization
Camera count
Online cameras
Offline cameras
Reconnect count
Stream failure count
Current application version
Current Wyze Bridge version
```

---

# 39. Security

Never commit secrets to Git.

Protected values include:

- Wyze email.
- Wyze password.
- API ID.
- API key.
- MFA/session tokens.
- local stream credentials.

Use:

```text
.env
```

with permissions restricted to the appliance user.

Minimum:

```bash
chmod 600 .env
```

Ensure:

```text
.env
```

is in:

```text
.gitignore
```

---

# 40. Network Exposure

By default:

- Do not port-forward camera services at the router.
- Do not enable router DMZ.
- Do not publicly expose RTSP.
- Do not publicly expose WebRTC services.
- Do not publicly expose the administrative dashboard.

The camera wall is a local-LAN appliance.

Remote viewing is a separate future feature.

---

# 41. Repository Layout

Recommended:

```text
camera-wall/
│
├── docker-compose.yml
├── .env.example
├── .gitignore
├── README.md
│
├── app/
│   ├── frontend/
│   └── backend/
│
├── config/
│   └── cameras.json
│
├── macos/
│   ├── install.sh
│   ├── configure-power.sh
│   ├── configure-kiosk.sh
│   ├── diagnostics.sh
│   └── launchd/
│       ├── com.camerawall.kiosk.plist
│       └── com.camerawall.runtime.plist
│
├── docker/
│   └── Dockerfile
│
├── docs/
│   ├── INSTALL-MAC.md
│   ├── NETWORKING.md
│   ├── TROUBLESHOOTING.md
│   └── RECOVERY.md
│
└── tests/
```

---

# 42. Installation Workflow

Target workflow:

```bash
git clone <repository>
cd camera-wall
cp .env.example .env
```

Configure credentials.

Then:

```bash
./macos/install.sh
```

Installer should guide or automate:

1. Architecture validation.
2. macOS version validation.
3. Container runtime detection.
4. ARM64 image validation.
5. Container deployment.
6. Camera discovery.
7. Network validation.
8. Browser installation.
9. LaunchAgent installation.
10. power recovery configuration checks.
11. sleep settings validation.
12. final system test.

---

# 43. Diagnostics Command

Provide:

```bash
./macos/diagnostics.sh
```

Output:

```text
Mac model
macOS version
CPU architecture
RAM
disk space
Ethernet status
LAN address
container runtime
container architecture
container status
Wyze Bridge version
Bridge health
camera list
camera health
WebRTC test
UDP test
browser process
display resolution
launchd status
power-recovery setting
```

Secrets must be redacted.

---

# 44. Production Image Pinning

During development:

```text
latest
```

may be used temporarily.

Before production:

1. Identify known-good Wyze Bridge release.
2. Pin that release.
3. Record image digest if practical.
4. Record Camera Wall application version.
5. Keep previous known-good release available for rollback.

Example:

```yaml
image: idisposablegithub365/wyze-bridge:4.x.y
```

Do not allow uncontrolled backend upgrades.

---

# 45. macOS Update Policy

Automatic disruptive macOS updates are undesirable for an appliance.

Production policy:

- Disable automatic major-version installation.
- Permit update downloads if desired.
- Apply updates during maintenance windows.
- Re-run camera/network acceptance tests after significant macOS updates.
- Re-run container networking validation after major Docker/Colima updates.

---

# 46. Browser Update Policy

Browser updates may affect kiosk flags or WebRTC behavior.

After browser updates validate:

- kiosk startup.
- autoplay.
- WebRTC.
- hardware decode.
- fullscreen behavior.
- eight simultaneous streams.

---

# 47. Failure Recovery Matrix

## Individual camera offline

Expected:

```text
Tile → Offline
Other cameras → unaffected
Camera reconnects automatically
```

## Wi-Fi camera disconnect

Expected:

```text
Tile → Reconnecting
Camera rejoins Wi-Fi
Stream automatically returns
```

## Ethernet disconnect

Expected:

```text
All remote streams → reconnecting
UI remains active
Ethernet restored
Streams recover automatically
```

## Wyze Bridge crash

Expected:

```text
Container restart policy restarts bridge
UI shows degraded status
Streams re-establish
```

## Application backend crash

Expected:

```text
Container automatically restarts
Browser reconnects
```

## Chromium crash

Expected:

```text
launchd relaunches browser
```

## Docker Desktop crash

Expected:

```text
Runtime is restarted
Containers restart
Browser reconnects
```

## Colima VM crash

Expected:

```text
Runtime supervisor restarts VM
Docker Engine starts
Containers restart
Browser reconnects
```

## macOS reboot

Expected:

```text
CameraWall logs in
runtime starts
containers start
browser starts
camera wall returns
```

## AC power loss

Expected:

```text
Power restored
Mac starts automatically
CameraWall logs in
system returns to camera matrix
```

---

# 48. Initial Bring-Up Sequence

Development must proceed in this order.

## Gate 1 — Mac Platform

Verify:

- M4 detected.
- ARM64 architecture.
- HDMI 4K60.
- Ethernet.
- macOS version.
- power restore behavior.

## Gate 2 — Wyze Bridge

Verify:

- ARM64 image.
- authentication.
- camera discovery.
- one stream.
- WebRTC.
- RTSP.

## Gate 3 — Network Mode

Test:

```text
Docker bridge
↓
Docker host mode if needed
↓
Colima bridged VM if needed
```

Select production network architecture.

## Gate 4 — Eight Streams

Verify all target cameras concurrently.

Do not build substantial frontend features before this gate passes.

## Gate 5 — Camera Wall UI

Build the actual dashboard.

## Gate 6 — Kiosk

Configure native Chromium and `launchd`.

## Gate 7 — Resilience

Simulate failures.

## Gate 8 — Burn-In

72-hour unattended test.

---

# 49. 72-Hour Burn-In

Before production deployment, operate continuously for:

```text
72 hours
```

Monitor:

- camera disconnect count.
- successful reconnect count.
- failed reconnect count.
- WebRTC failures.
- browser crashes.
- container restarts.
- runtime restarts.
- memory growth.
- CPU load.
- frozen streams.
- macOS sleep events.
- display interruptions.

Target:

```text
Zero manual intervention
```

---

# 50. Performance Targets

For eight cameras:

### Display

```text
3840 × 2160 @ 60 Hz
```

### Stream latency

Goal:

```text
< 2 seconds
```

Preferred:

```text
< 1 second
```

where source-camera behavior permits.

### Host CPU

No strict low percentage is required because the M4 has substantial reserve capacity, but abnormal sustained CPU usage must trigger investigation for unintended transcoding or decode inefficiency.

### Memory

Target complete system memory use should remain comfortably below the 16 GB physical limit with no progressive leak during burn-in.

---

# 51. V1 Acceptance Criteria

## Mac appliance behavior

- [ ] Runs on an M4 Mac mini.
- [ ] Uses native ARM64 backend containers.
- [ ] Produces 4K60 HDMI output.
- [ ] Uses dedicated CameraWall account.
- [ ] Mac sleep does not interrupt monitoring.
- [ ] Browser starts automatically.
- [ ] Browser restarts after crash.
- [ ] Containers start automatically.
- [ ] Selected container runtime starts automatically.
- [ ] System returns after reboot without operator intervention.
- [ ] System returns after AC power restoration without operator intervention.

## Networking

- [ ] Production network mode has been explicitly selected.
- [ ] Eight cameras remain connected for 24 hours.
- [ ] UDP/P2P behavior is stable.
- [ ] Camera reconnect works.
- [ ] Ethernet reconnect works.
- [ ] Router restart recovery works.
- [ ] Internet outage behavior is documented.

## Cameras

- [ ] Eight simultaneous streams supported.
- [ ] Individual failures are isolated.
- [ ] Frozen feeds are detected.
- [ ] Frozen feeds reconnect.
- [ ] Fullscreen selection works.
- [ ] Camera names display.
- [ ] Offline status displays.

## Security

- [ ] Secrets absent from Git.
- [ ] `.env` permissions restricted.
- [ ] No public router port forwarding.
- [ ] CameraWall user is non-admin.
- [ ] FileVault tradeoff explicitly accepted for unattended mode.

## Reliability

- [ ] 72-hour burn-in passes.
- [ ] No manual intervention during burn-in.
- [ ] No progressive memory leak.
- [ ] No recurring browser crash.
- [ ] No recurring container crash.
- [ ] No camera requires manual stream reset.

---

# 52. Explicit Non-Goals for V1

Do not add these unless required to complete the camera wall:

- Native Swift application.
- iPhone application.
- Android application.
- public cloud hosting.
- remote Internet viewing.
- continuous video recording.
- AI person detection.
- facial recognition.
- license-plate recognition.
- multi-site management.
- multi-tenant user system.
- subscription billing.
- HomeKit integration.

---

# 53. Future Expansion

The architecture should permit later addition of:

```text
Frigate
NVR storage
person detection
vehicle detection
motion zones
event recording
remote VPN access
multiple televisions
ONVIF cameras
RTSP cameras
Reolink
UniFi Protect
Amcrest
Hikvision
```

The Camera Wall frontend should use a normalized camera abstraction so that Wyze is not permanently embedded in the UI architecture.

---

# 54. Preferred Production Architecture

The preferred initial target is:

```text
┌─────────────────────────────────────────────┐
│                M4 MAC MINI                  │
│                                             │
│  macOS                                      │
│                                             │
│  ┌───────────────────────────────────────┐  │
│  │ Native Chromium                      │  │
│  │ Camera Wall                          │  │
│  │ WebRTC playback                      │  │
│  │ Apple hardware decode                │  │
│  └───────────────────┬───────────────────┘  │
│                      │                      │
│  ┌───────────────────▼───────────────────┐  │
│  │ ARM64 Container Runtime              │  │
│  │                                       │  │
│  │  ┌─────────────────────────────────┐  │  │
│  │  │ Camera Wall API                 │  │  │
│  │  └─────────────────────────────────┘  │  │
│  │                                       │  │
│  │  ┌─────────────────────────────────┐  │  │
│  │  │ Wyze Bridge + go2rtc            │  │  │
│  │  └─────────────────────────────────┘  │  │
│  └───────────────────────────────────────┘  │
│                                             │
└──────────────────────┬──────────────────────┘
                       │ HDMI
                       ▼
                     4K TV
```

If Docker Desktop networking is not sufficiently reliable:

```text
┌─────────────────────────────────────────────┐
│ M4 MAC MINI                                 │
│                                             │
│ macOS                                       │
│ ├── Native Chromium                        │
│ │                                           │
│ └── ARM64 Linux VM                         │
│     └── Docker Engine                      │
│         ├── Wyze Bridge                    │
│         └── Camera Wall API                │
│                                             │
└──────────────────────┬──────────────────────┘
                       │ HDMI
                       ▼
                     4K TV
```

The presentation layer remains unchanged.

---

# 55. Development Principle

The Mac mini is not being used as a general-purpose computer.

It is being turned into a dedicated camera appliance.

The final operational experience should be:

```text
Power available
      ↓
Mac starts
      ↓
Cameras appear
      ↓
Leave it running
```

Infrastructure complexity must remain invisible during routine operation.

---

# 56. Definition of Done

The project is production-ready when:

> An M4 Mac mini connected to a 4K television can automatically boot after power restoration, enter a dedicated macOS camera-wall session, start its ARM64 streaming and application services, launch a native Chromium camera matrix, display at least eight Wyze cameras simultaneously at low latency, independently recover failed or frozen streams, survive network and application failures, and operate for 72 hours without manual intervention.

---

# 57. Key Engineering Decision Summary

```text
Hardware:
M4 Mac mini / 16 GB / 256 GB+

OS:
macOS 26.5+

Presentation:
Native Chromium

Frontend:
React + TypeScript

Streaming:
Wyze Bridge + go2rtc

Primary transport:
WebRTC

Backend:
ARM64 containers

Initial runtime:
Docker Desktop

Networking sequence:
Docker bridge
→ Docker host networking if required
→ Colima bridged ARM64 Linux VM if required

Startup supervision:
launchd

Power recovery:
Start up when power is connected = Always

Unattended login:
Dedicated CameraWall user

FileVault:
Off for fully unattended power-loss recovery

Recording:
Not part of V1

NVR / AI:
Future expansion
