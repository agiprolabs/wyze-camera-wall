# Camera Wall

A native macOS appliance that shows your Wyze cameras on a TV, continuously,
with no browser and no Docker.

Point a Mac mini at a television, and it boots straight into a grid of live
camera feeds — recovering on its own from camera drops, network loss, crashes
and power cuts, without anyone touching a keyboard.

```text
Wyze cameras ──LAN P2P──> wyze-bridge ──RTSP──> CameraWall.app ──HDMI──> TV
                          (Go, native)          (Swift, VideoToolbox)
```

**Status:** working and in use. Streams live video, survives reconnects.
Not yet burned in for 72 hours; see [Roadmap](#roadmap).

---

## Why this exists

Wyze cameras have no usable local video output. The usual answer is
[docker-wyze-bridge](https://github.com/IDisposable/docker-wyze-bridge) plus a
browser in kiosk mode, which works but drags in Docker Desktop, a Linux VM, a
container-NAT problem, and a browser rendering eight video elements forever.

On a Mac none of that is necessary:

- **The bridge is a Go program that happens to ship in a container.** It builds
  `CGO_ENABLED=0` with no Linux-specific dependency, so it runs natively — and
  the camera↔bridge NAT problem simply stops existing, because there is no
  container NAT to traverse.
- **The display doesn't need a browser.** RTSP over loopback into VideoToolbox
  and `AVSampleBufferDisplayLayer` means frames go decoder → IOSurface →
  compositor without passing through app code. No WebRTC negotiation, no kiosk
  flags, no autoplay policy, no multi-GB browser.

## Features

- **Native, no Docker.** Three helper binaries and one app.
- **Unattended sign-in**, including 2FA via a TOTP secret.
- **Per-site awareness.** Cameras at other locations are detected and hidden by
  default, so the same install works at every site with the same credentials.
- **Real liveness.** Stall detection from decoded-frame progress — the bridge
  reports "streaming" for cameras with no media path at all.
- **Per-camera isolation.** Independent state machines and capped backoff; one
  failing camera never restarts another.
- **Web dashboard** for setup and administration, so provisioning needs no
  keyboard attached to the TV.
- **TV-first UI.** Arrows select, Enter fullscreens, Escape returns.

## Requirements

Apple Silicon Mac, macOS 14+, Xcode Command Line Tools, Go, Node, and a Wyze
account with API credentials. Full Xcode is **not** required.

## Quick start

```bash
git clone https://github.com/<you>/camera-wall.git
cd camera-wall

./scripts/build-helpers.sh    # native arm64 bridge + go2rtc
./scripts/build-app.sh        # CameraWall.app

./.build/helpers/camerawall-config &   # dashboard on http://127.0.0.1:5081
```

Open the dashboard, enter your Wyze credentials, then:

```bash
./scripts/run-bridge.sh &
open ./.build/CameraWall.app --args --fullscreen
```

### Credentials

You need **four** values, plus a fifth if the account has 2FA:

| | |
|---|---|
| `WYZE_EMAIL` / `WYZE_PASSWORD` | your account |
| `WYZE_API_ID` / `WYZE_API_KEY` | [Wyze Developer Console](https://developer-api-console.wyze.com/#/apikey/view) |
| `WYZE_TOTP_KEY` | the authenticator **setup key**, not a 6-digit code |

All are stored in the macOS Keychain, never on disk in plaintext.

**Signing in with Google or Apple?** That cannot work — the OAuth flow returns
no token an API client can use. Add a password to the same account via the
forgot-password flow, then switch 2FA to an authenticator app.
[docs/CREDENTIALS.md](docs/CREDENTIALS.md) has the full path, including why SMS
and email 2FA will pass your setup test and then fail every power cut.

## How it fits together

| Component | What it does |
|---|---|
| `wyze-bridge` + `go2rtc` | authenticate, discover cameras, expose RTSP on `127.0.0.1:8554` |
| `camerawall-config` | dashboard + config API; owns credentials and camera settings |
| `CameraWall.app` | reads config, renders tiles; owns no state |

The app writes nothing, on purpose: a wall that is crash-looping on bad config
must be fixable from somewhere other than itself.

## Two sites

Install the same build at each location with the same credentials. Each
appliance compares camera IPs against its own networks and shows only what it
can reach; cameras elsewhere are marked remote and hidden.

Nothing is per-site configured. A second location is a plain install.

## Troubleshooting

```bash
.build/bin/rtsp-probe rtsp://127.0.0.1:8554/<camera> 15
```

Decodes a stream headlessly and reports resolution, frame rate, bitrate and
time-to-first-frame. When a tile is dark, this tells you whether the problem is
the stream or the app.

Three things that look like bugs and are not:

- **First connect takes 30+ seconds.** TUTK P2P discovery is slow, and RTSP
  returns 404 until the producer exists. 404 means "still connecting".
- **A camera shows `streaming` but nothing renders.** The bridge's state
  tracks the Wyze *cloud* session, not whether bytes reach you.
- **Cameras at another location never connect.** Expected — see
  [docs/CAMERAS.md](docs/CAMERAS.md).

## Security

- Never expose any port to the internet. Use a VPN for remote access.
- Secrets live in the Keychain; the API reports presence, never values.
- The dashboard binds loopback by default; LAN binding requires a setup token.
- Unattended auto-login requires FileVault off — a deliberate tradeoff,
  documented in the PRD, mitigated by Keychain storage and a dedicated
  non-admin account.

## Documentation

| | |
|---|---|
| [BUILDING.md](docs/BUILDING.md) | toolchain, signing, unsupported-build policy |
| [CREDENTIALS.md](docs/CREDENTIALS.md) | Wyze auth, Google sign-in, TOTP |
| [CAMERAS.md](docs/CAMERAS.md) | transports, sites, outage behaviour |
| [NATIVE-PORT-NOTES.md](docs/NATIVE-PORT-NOTES.md) | running the bridge outside its container |
| [PLAN.md](docs/PLAN.md) | build phases and status |
| `wyze-camera-wall-prd-v4-native-mac.md` | the specification |

## Roadmap

Working: native helpers, unattended auth, RTSP/H.264 decode, grid, fullscreen,
per-site detection, stall detection, dashboard.

Not yet: launchd supervision and auto-start, kiosk/auto-login provisioning,
audio in fullscreen, notarized builds, 72-hour burn-in.

## Credits

Built on [IDisposable/docker-wyze-bridge](https://github.com/IDisposable/docker-wyze-bridge)
and [AlexxIT/go2rtc](https://github.com/AlexxIT/go2rtc). This project would not
be possible without either, and it runs the bridge in a configuration its
authors do not support — please reproduce issues on Linux before reporting them
upstream.

Not affiliated with or endorsed by Wyze Labs.

## License

MIT — see [LICENSE](LICENSE).
