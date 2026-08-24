# PRD — Local Wyze Camera Wall System

## 1. Product Summary

Build a dedicated, always-on camera monitoring system that displays multiple Wyze camera feeds simultaneously on a television.

The system will use a local mini-PC connected directly to the television over HDMI. The mini-PC will:

- Connect to Wyze cameras.
- Convert/proxy Wyze camera feeds into standard local video streams.
- Render a configurable multi-camera dashboard.
- Operate continuously without normal user interaction.
- Automatically recover from camera, network, browser, container, or system failures.
- Boot directly into the camera-wall interface after power loss or restart.

The initial product is intended primarily as a live monitoring system rather than a full NVR.

---

## 2. Primary Objective

Create a reliable local security-monitor experience comparable to a traditional NVR camera matrix while continuing to use existing Wyze cameras.

Target experience:

```text
Power On
   ↓
Mini-PC boots
   ↓
Docker services start
   ↓
Wyze camera streams establish
   ↓
Camera Wall launches
   ↓
TV automatically displays all cameras
```

No keyboard, mouse, login screen, desktop interaction, or manual application launch should be required during normal operation.

---

## 3. Goals

### 3.1 Core Goals

The system must:

1. Display 4–8 Wyze cameras simultaneously.
2. Prioritize low-latency live video.
3. Run continuously 24/7.
4. Automatically reconnect disconnected cameras.
5. Automatically recover from software failures.
6. Support multiple camera-grid layouts.
7. Allow individual cameras to be expanded fullscreen.
8. Provide clear camera status indicators.
9. Run primarily on the local network.
10. Be simple to configure and maintain.
11. Allow future expansion beyond Wyze.
12. Avoid dependence on the television's native smart-TV operating system.

---

## 4. Non-Goals for V1

V1 does not need:

- Cloud-hosted camera viewing.
- Mobile applications.
- Remote public Internet access.
- Facial recognition.
- License-plate recognition.
- Continuous NVR recording.
- Historical timeline playback.
- Advanced video analytics.
- Multi-user account management.
- Complex permissions.
- Native Roku, Samsung, LG, Fire TV, or Android TV applications.

These can be added later.

---

## 5. Target Hardware

### 5.1 Mini-PC

Recommended minimum:

```text
CPU: Intel N100 / N150 or better
RAM: 16 GB
Storage: 256–512 GB NVMe
Networking: 1 Gb Ethernet minimum
Video: HDMI 2.0 or better
Resolution: 4K60 capable
Architecture: x86-64
```

Preferred:

```text
Intel N150
16 GB RAM
512 GB NVMe SSD
2.5 Gb Ethernet
Wi-Fi 6
HDMI 2.0+
```

The system should nevertheless remain deployable on more powerful Intel Core or AMD Ryzen hardware.

---

## 6. Physical Architecture

```text
                    Internet
                       │
                    Router
                       │
             ┌─────────┴──────────┐
             │                    │
          Ethernet              Wi-Fi
             │                    │
        Camera Server       Wyze Cameras
             │
        ┌────┴────┐
        │ Mini-PC │
        └────┬────┘
             │
            HDMI
             │
          4K TV
```

The mini-PC should be connected to the LAN through Ethernet.

Wyze cameras may remain connected through Wi-Fi.

---

## 7. Software Architecture

Recommended architecture:

```text
Wyze Cameras
      │
      ▼
Wyze Bridge
      │
      ▼
go2rtc / Stream Layer
      │
      ├── WebRTC
      ├── RTSP
      └── HLS
      │
      ▼
Camera Wall Application
      │
      ▼
Chromium Kiosk
      │
      ▼
HDMI Television
```

---

## 8. Technology Stack

### 8.1 Operating System

Preferred:

Ubuntu Linux LTS.

System should be configured for unattended boot and automatic login into the camera-wall environment.

### 8.2 Container Platform

Docker + Docker Compose.

Primary containers:

```text
wyze-bridge
camera-wall
optional reverse-proxy
optional monitoring service
```

### 8.3 Camera Integration

Use an actively maintained Wyze Bridge implementation capable of exposing Wyze camera feeds through standardized protocols.

Required protocols:

- WebRTC
- RTSP
- HLS

Primary playback protocol:

WebRTC.

RTSP should remain available for future integrations.

HLS should be available as a fallback.

---

## 9. Frontend Application

Recommended stack:

```text
React
TypeScript
Vite
CSS Grid
WebRTC
```

The application should be designed specifically for television display rather than desktop browsing.

---

## 10. User Interface

### 10.1 Default Dashboard

Example six-camera layout:

```text
┌──────────────────────────────────────────────────────┐
│ CAMERA WALL                               11:42 AM   │
├──────────────────┬──────────────────┬────────────────┤
│                  │                  │                │
│ FRONT ENTRANCE   │ STORE FRONT      │ REGISTER       │
│                  │                  │                │
├──────────────────┼──────────────────┼────────────────┤
│                  │                  │                │
│ WAREHOUSE        │ KITCHEN          │ BACK ENTRANCE  │
│                  │                  │                │
└──────────────────┴──────────────────┴────────────────┘
```

Video should consume nearly all available screen space.

UI chrome should be minimal.

---

## 11. Supported Layouts

V1 must support:

### 1 Camera

```text
1 × 1
```

### 4 Cameras

```text
2 × 2
```

### 6 Cameras

```text
3 × 2
```

### 8 Cameras

```text
4 × 2
```

### 9 Cameras

```text
3 × 3
```

Layout should automatically adapt to the number of enabled cameras unless the administrator manually selects a layout.

---

## 12. Camera Tile Requirements

Each camera tile should support:

- Live video.
- Camera name.
- Connection status.
- Optional FPS indicator.
- Optional latency indicator.
- Offline indicator.
- Reconnecting indicator.
- Fullscreen activation.
- Automatic reconnection.
- Configurable display order.

Example:

```text
┌─────────────────────────────┐
│ FRONT ENTRANCE          ●   │
│                             │
│                             │
│         LIVE VIDEO          │
│                             │
│                             │
└─────────────────────────────┘
```

Status:

```text
● Online
● Connecting
● Offline
```

Colors may be selected during implementation.

---

## 13. Fullscreen Mode

Selecting a camera should expand that camera to the entire display.

Example:

```text
┌────────────────────────────────────────────────────┐
│ FRONT ENTRANCE                                     │
│                                                    │
│                                                    │
│                                                    │
│                    LIVE VIDEO                      │
│                                                    │
│                                                    │
│                                                    │
└────────────────────────────────────────────────────┘
```

Fullscreen mode should support:

- Remote or keyboard selection.
- Escape/back navigation.
- Optional automatic return to grid.
- Configurable automatic-return timeout.

Default:

30 seconds.

Timeout should be configurable or disabled.

---

## 14. Configuration

Camera configuration should not be hard-coded into application components.

Use a configuration object or server-side configuration endpoint.

Example:

```json
{
  "cameras": [
    {
      "id": "front-door",
      "name": "Front Entrance",
      "stream": "front-door",
      "enabled": true,
      "order": 1
    },
    {
      "id": "register",
      "name": "Register",
      "stream": "register",
      "enabled": true,
      "order": 2
    }
  ]
}
```

Configuration should support:

- Camera name.
- Stream identifier.
- Enabled/disabled state.
- Sort position.
- Preferred aspect mode.
- Audio enabled/disabled.
- Camera groups in future versions.

---

## 15. Administration Interface

Provide a simple settings screen.

Administrator should be able to:

- Enable camera.
- Disable camera.
- Rename camera.
- Reorder cameras.
- Select grid layout.
- Change fullscreen timeout.
- Restart a camera stream.
- Restart all streams.
- View system status.

Advanced configuration may require authentication.

---

## 16. Stream Behavior

### 16.1 Primary Transport

Use WebRTC whenever available.

Advantages:

- Low latency.
- Browser-native playback.
- Suitable for real-time surveillance.
- Avoids large HLS delay.

---

## 17. Transcoding Strategy

Avoid transcoding whenever possible.

Preferred:

```text
Camera H.264
    ↓
Restream / Remux
    ↓
Browser
```

Avoid:

```text
Camera
  ↓
Decode
  ↓
Transcode
  ↓
Encode
  ↓
Browser
```

unless required for compatibility.

This reduces:

- CPU usage.
- GPU usage.
- Power consumption.
- Heat.
- Latency.

---

## 18. Hardware Acceleration

The application architecture should permit Intel Quick Sync hardware acceleration.

Potential future FFmpeg acceleration:

```text
VAAPI
QSV
```

Hardware transcoding should not be enabled by default unless needed.

---

## 19. Resilience Requirements

Continuous operation is a core requirement.

The system must automatically recover from:

- Camera disconnect.
- Wi-Fi interruption.
- LAN interruption.
- Wyze Bridge restart.
- WebRTC connection failure.
- Browser crash.
- Frontend application crash.
- Docker container crash.
- Mini-PC restart.
- Power outage.

---

## 20. Camera Reconnection

Each camera should maintain an independent connection state.

Suggested strategy:

```text
Connection lost
      ↓
Wait 1 second
      ↓
Reconnect
      ↓
Failure
      ↓
Wait 2 seconds
      ↓
Reconnect
      ↓
Failure
      ↓
Wait 5 seconds
      ↓
Reconnect
```

Use capped exponential backoff.

Maximum retry delay:

30 seconds.

A failing camera must not cause the other feeds to restart.

---

## 21. Stream Stall Detection

Connection status alone is insufficient.

The application should detect frozen video.

Possible stall criteria:

- No decoded frames for X seconds.
- WebRTC stats show no incoming bytes.
- Current playback time ceases advancing.
- Media stream enters failed state.

Recommended initial threshold:

10 seconds.

When detected:

```text
Stall
  ↓
Destroy player
  ↓
Create new WebRTC session
  ↓
Resume playback
```

---

## 22. Browser Watchdog

A system-level watchdog should detect whether Chromium or the frontend has failed.

Example:

```text
systemd
   ↓
Chromium process monitor
   ↓
Restart Chromium if terminated
```

The page may also periodically perform an application health check.

If frontend health fails repeatedly:

Reload application.

---

## 23. Docker Reliability

All services should use:

```yaml
restart: unless-stopped
```

or equivalent.

Dependencies should have health checks.

Example:

```text
Wyze Bridge
   ↓ healthy
Camera Wall
   ↓ healthy
Chromium
```

---

## 24. Boot Experience

Desired boot sequence:

```text
POWER RESTORED
      ↓
Linux boots
      ↓
Network initialized
      ↓
Docker starts
      ↓
Wyze Bridge starts
      ↓
Camera Wall starts
      ↓
Chromium kiosk launches
      ↓
Dashboard appears
```

No operator intervention.

---

## 25. Kiosk Mode

Launch Chromium in fullscreen kiosk mode.

Desired properties:

- No URL bar.
- No tabs.
- No window borders.
- No mouse required.
- No desktop visible.
- Autoplay permitted.
- Screen saver disabled.
- Display sleep disabled.

Example concept:

```bash
chromium \
  --kiosk \
  --no-first-run \
  --disable-session-crashed-bubble \
  --autoplay-policy=no-user-gesture-required \
  http://localhost
```

Exact flags should be validated against the installed Chromium version.

---

## 26. Display Resolution

Primary target:

```text
3840 × 2160
60 Hz
```

The camera wall must remain responsive at 4K.

UI should also correctly scale at:

```text
1920 × 1080
```

---

## 27. Aspect Ratio Handling

Camera feeds should preserve native aspect ratio.

Support:

```text
contain
cover
```

Default:

`cover`

Administrator should be able to override individual cameras where necessary.

---

## 28. Audio

Audio should be disabled by default.

Reason:

Multiple simultaneous camera feeds would produce unusable overlapping audio.

Fullscreen mode may optionally enable camera audio.

Example behavior:

```text
Grid:
all feeds muted

Fullscreen:
selected feed optionally unmuted
```

---

## 29. Performance Targets

For an eight-camera installation:

### CPU

Target:

<50% average utilization during normal restreaming.

### RAM

Target:

<8 GB total system utilization.

### Latency

Goal:

<2 seconds glass-to-glass.

Preferred:

<1 second where Wyze stream architecture permits.

### UI

Target:

60 FPS interface rendering.

Video FPS depends on camera stream.

---

## 30. Network Requirements

The mini-PC should use wired Ethernet.

Approximate bandwidth planning:

Assume:

```text
8 cameras
× 4 Mbps each
= 32 Mbps incoming
```

A 1 Gb Ethernet connection provides substantial capacity.

Network should support at least:

```text
100 Mbps usable LAN bandwidth
```

1 Gb is strongly preferred.

---

## 31. Network Segmentation

Future enhancement:

Place IoT cameras on a dedicated VLAN.

Example:

```text
VLAN 10 — Primary LAN
VLAN 20 — Cameras / IoT
```

Camera server should be permitted to access the IoT VLAN.

General client devices should not necessarily require direct camera access.

---

## 32. Security

The following secrets must not be committed to Git:

- Wyze username.
- Wyze password.
- API keys.
- Authentication tokens.
- MFA secrets.
- Stream credentials.

Use:

```text
.env
Docker secrets
environment variables
```

Ensure:

```text
.env
```

is included in:

```text
.gitignore
```

---

## 33. Local Access

V1 should bind the camera-wall administrative interface to the local network only.

Do not expose directly to the public Internet.

Example:

```text
192.168.x.x
```

Remote viewing is outside V1 scope.

---

## 34. Logging

System should produce structured logs for:

- Camera connected.
- Camera disconnected.
- Camera reconnect attempt.
- Stream stall.
- WebRTC failure.
- Wyze Bridge failure.
- Frontend error.
- Watchdog restart.
- Container restart.

Example:

```text
2026-08-24T11:15:04Z
camera=front-door
event=stream_reconnected
attempt=2
```

---

## 35. System Health Dashboard

Provide a lightweight status view showing:

```text
System uptime
CPU usage
RAM usage
Disk usage
Camera count
Online cameras
Offline cameras
Stream reconnect count
Bridge status
```

Example:

```text
SYSTEM HEALTH

Uptime:       14d 08h
CPU:          18%
Memory:       3.2 / 16 GB
Disk:         17%

Cameras:      8
Online:       8
Offline:      0

Wyze Bridge:  Healthy
Camera Wall:  Healthy
```

---

## 36. API

Backend should provide a simple internal API.

Suggested endpoints:

```text
GET /api/health

GET /api/cameras

GET /api/cameras/:id

POST /api/cameras/:id/reconnect

PUT /api/cameras/:id

POST /api/system/restart-streams
```

Potential response:

```json
{
  "id": "front-door",
  "name": "Front Entrance",
  "online": true,
  "streaming": true,
  "latencyMs": 613,
  "lastFrame": "2026-08-24T19:12:55Z"
}
```

---

## 37. Remote-Control Support

The UI should be navigable using:

- Arrow keys.
- Enter.
- Escape.
- Bluetooth remote.
- USB remote.

Interaction model:

```text
Arrow keys → select camera
Enter      → fullscreen
Escape     → grid
```

Mouse support may remain available but is not required.

---

## 38. Camera Selection

The currently selected camera should have a subtle focus indicator.

Selection must remain clearly visible from television viewing distance.

Avoid tiny controls or desktop-style interaction patterns.

---

## 39. Optional Motion Highlighting

Future V1.x enhancement:

If motion/event data becomes available, briefly highlight the associated camera.

Example:

```text
Motion detected
      ↓
Camera border highlights
      ↓
Optional automatic enlargement
```

Automatic camera switching should be configurable.

---

## 40. Future NVR Support

Architecture should permit future addition of:

```text
Frigate
```

without requiring replacement of the camera-wall frontend.

Possible future architecture:

```text
Wyze Cameras
      ↓
Wyze Bridge
      ↓
go2rtc
      ├──────── Camera Wall
      │
      └──────── Frigate
                    ↓
                Recording
                Detection
                Events
```

---

## 41. Future AI Detection

Potential future functionality:

- Person detection.
- Vehicle detection.
- Animal detection.
- Package detection.
- Occupancy.
- Loitering.
- Camera-specific zones.
- Alerts.

Not required for V1.

---

## 42. Future Recording

If continuous recording is added, storage should be externalized from the application SSD.

Potential hardware:

```text
4–16 TB HDD
NAS
USB DAS
Dedicated NVR storage
```

Recording should not compete with the boot/system drive.

---

## 43. Camera Abstraction

Frontend code should not depend directly on Wyze-specific camera implementation.

Use a normalized camera model.

Example:

```typescript
interface Camera {
  id: string
  name: string
  streamUrl: string
  status: "online" | "offline" | "connecting"
  enabled: boolean
}
```

This allows future integration with:

- Reolink.
- UniFi Protect.
- Amcrest.
- Hikvision.
- ONVIF cameras.
- Generic RTSP cameras.

---

## 44. Repository Structure

Recommended:

```text
camera-wall/
│
├── docker-compose.yml
├── .env.example
├── README.md
│
├── frontend/
│   ├── src/
│   │   ├── components/
│   │   ├── hooks/
│   │   ├── pages/
│   │   ├── services/
│   │   └── types/
│   └── package.json
│
├── backend/
│   ├── src/
│   ├── config/
│   └── package.json
│
├── scripts/
│   ├── install.sh
│   ├── kiosk.sh
│   └── healthcheck.sh
│
├── systemd/
│   └── camera-wall-kiosk.service
│
└── docs/
    ├── INSTALL.md
    ├── CONFIGURATION.md
    └── TROUBLESHOOTING.md
```

---

## 45. Deployment

Installation should eventually be reduced to approximately:

```bash
git clone <repository>
cd camera-wall
cp .env.example .env
```

Administrator edits Wyze credentials/configuration.

Then:

```bash
docker compose up -d
```

Install kiosk service:

```bash
sudo ./scripts/install.sh
```

Reboot.

Camera wall should start automatically.

---

## 46. Installation Script

The installation script should:

1. Detect Ubuntu version.
2. Install Docker if necessary.
3. Install Docker Compose.
4. Install Chromium.
5. Configure kiosk user.
6. Configure automatic login.
7. Disable display sleep.
8. Install systemd services.
9. Enable Docker services.
10. Test camera-wall endpoint.
11. Configure reboot recovery.

Script should be idempotent wherever practical.

---

## 47. Diagnostics

Provide:

```bash
./scripts/diagnostics.sh
```

Output should include:

```text
OS
Kernel
CPU
Memory
Disk
Network
Docker status
Container status
Bridge health
Camera count
Camera health
Frontend health
Chromium status
```

This simplifies maintenance.

---

## 48. Failure Modes

### Camera offline

Expected:

Tile reports offline while other cameras continue normally.

### Wyze Bridge offline

Expected:

All affected tiles report reconnecting.

System attempts automatic bridge recovery.

### Internet offline

Expected:

Any camera streams capable of remaining locally connected continue.

Cloud-dependent connection establishment may fail until Internet connectivity returns.

### LAN unavailable

Expected:

Dashboard remains running and reconnects streams when network returns.

### Chromium crash

Expected:

systemd restarts Chromium automatically.

### Docker crash

Expected:

Docker restart policy restores services.

### Power outage

Expected:

Machine reboots automatically and returns to camera wall.

---

## 49. Acceptance Criteria

V1 is complete when all of the following pass.

### Startup

- [ ] System automatically boots after power restoration.
- [ ] Docker automatically starts.
- [ ] Camera services automatically start.
- [ ] Chromium automatically starts.
- [ ] Camera wall appears without user interaction.

### Cameras

- [ ] At least 8 configured cameras are supported.
- [ ] All enabled feeds can display simultaneously.
- [ ] Individual camera failures do not affect other streams.
- [ ] Failed streams automatically reconnect.
- [ ] Frozen streams are detected and restarted.

### Interface

- [ ] 2×2 layout works.
- [ ] 3×2 layout works.
- [ ] 4×2 layout works.
- [ ] 3×3 layout works.
- [ ] Fullscreen camera works.
- [ ] Back-to-grid navigation works.
- [ ] Camera names display correctly.
- [ ] Offline state is obvious.
- [ ] Remote/keyboard navigation works.

### Performance

- [ ] 8 simultaneous cameras operate reliably.
- [ ] UI remains responsive.
- [ ] No unnecessary transcoding occurs.
- [ ] Memory usage remains stable over 24 hours.
- [ ] No material memory leak appears over 24 hours.

### Recovery

- [ ] Camera disconnect/reconnect test passes.
- [ ] Ethernet disconnect/reconnect test passes.
- [ ] Internet disconnect/reconnect test passes.
- [ ] Wyze Bridge restart test passes.
- [ ] Browser kill/restart test passes.
- [ ] Mini-PC reboot test passes.

---

## 50. Burn-In Test

Before production deployment, run the complete camera wall continuously for:

```text
72 hours
```

Monitor:

- Memory growth.
- CPU utilization.
- Dropped streams.
- WebRTC reconnects.
- Camera freezes.
- Docker restarts.
- Browser crashes.

Target:

No manual intervention during the 72-hour test.

---

## 51. Development Phases

### Phase 1 — Camera Connectivity

Goal:

Establish reliable camera streams.

Tasks:

- Install Docker.
- Deploy Wyze Bridge.
- Authenticate with Wyze.
- Discover cameras.
- Confirm individual camera streams.
- Verify RTSP.
- Verify WebRTC.
- Verify multiple simultaneous feeds.

Exit criterion:

All target cameras can stream continuously.

### Phase 2 — Camera Wall MVP

Build:

- React frontend.
- Camera configuration.
- WebRTC player.
- Multi-camera grid.
- Camera names.
- Online/offline status.
- Fullscreen switching.

Exit criterion:

Eight-camera matrix runs in browser.

### Phase 3 — Resilience

Implement:

- Automatic reconnect.
- Frozen-stream detection.
- WebRTC retry handling.
- Browser watchdog.
- Docker health checks.
- Network recovery.

Exit criterion:

Common failures recover without human intervention.

### Phase 4 — Appliance Mode

Implement:

- Ubuntu kiosk account.
- Auto-login.
- Chromium kiosk.
- systemd startup.
- Screen-saver disabling.
- Automatic boot recovery.

Exit criterion:

Power cycling returns directly to camera wall.

### Phase 5 — Administration

Implement:

- Settings interface.
- Camera ordering.
- Enable/disable.
- Naming.
- Layout selection.
- System status.

Exit criterion:

Normal configuration does not require editing source code.

### Phase 6 — Production Burn-In

Run:

```text
72-hour continuous test
```

Resolve:

- Memory leaks.
- Connection leaks.
- Frozen streams.
- Unhandled errors.
- Browser instability.

Then deploy permanently.

---

## 52. Recommended V1 Architecture

Final target:

```text
┌──────────────────────────────────────────────┐
│                WYZE CAMERAS                  │
└──────────────────────┬───────────────────────┘
                       │
                       ▼
┌──────────────────────────────────────────────┐
│               WYZE BRIDGE                    │
│                                              │
│ Wyze authentication                          │
│ Camera discovery                             │
│ Stream acquisition                           │
└──────────────────────┬───────────────────────┘
                       │
                       ▼
┌──────────────────────────────────────────────┐
│                  go2rtc                      │
│                                              │
│ WebRTC                                       │
│ RTSP                                         │
│ HLS                                          │
└──────────────────────┬───────────────────────┘
                       │
                       ▼
┌──────────────────────────────────────────────┐
│             CAMERA WALL APP                  │
│                                              │
│ React                                        │
│ TypeScript                                   │
│ Camera health                                │
│ Grid manager                                 │
│ Fullscreen                                   │
│ Reconnection logic                           │
└──────────────────────┬───────────────────────┘
                       │
                       ▼
┌──────────────────────────────────────────────┐
│              CHROMIUM KIOSK                  │
└──────────────────────┬───────────────────────┘
                       │ HDMI
                       ▼
┌──────────────────────────────────────────────┐
│                   4K TV                      │
│                                              │
│ CAM 1   CAM 2   CAM 3   CAM 4               │
│ CAM 5   CAM 6   CAM 7   CAM 8               │
└──────────────────────────────────────────────┘
```

---

## 53. Development Principle

The system should behave like an appliance, not a computer.

The finished product should require approximately the same level of interaction as a conventional CCTV monitor:

```text
Turn it on.

Cameras appear.

Leave it running.
```

Infrastructure complexity should remain hidden from the operator.

---

## 54. Definition of Done

The project is considered production-ready when:

> A mini-PC connected to a television can display up to eight Wyze cameras continuously at low latency, survive stream/network/application failures, reboot unattended after loss of power, and return automatically to the multi-camera display without requiring a keyboard, mouse, or technical intervention.
