# Wyze Camera Wall

Turn a Mac mini into a dedicated security-monitor appliance: your Wyze cameras,
live on a TV, all the time.

No Docker. No browser. No cloud. No subscription.

```text
Wyze cameras ──local P2P──> go2rtc ──RTSP──> CameraWall.app ──HDMI──> TV
                            (MIT)            (Swift · VideoToolbox)
```

Plug in the TV, power on the Mac, and the wall appears. It recovers on its own
from camera dropouts, network loss, crashes and power cuts — no keyboard, no
mouse, nobody logging in.

**Status:** running in production on real hardware. Streams live 1080p, survives
crashes, restarts unattended. Not yet burned in for 72 hours.

---

## Why

Wyze cameras have no local video output, and the Wyze app is not a monitor. The
usual workaround is a Docker stack plus a browser in kiosk mode, which means a
container runtime, a Linux VM, a NAT problem, and a browser rendering eight
video elements forever.

On a Mac none of that is needed:

- **[go2rtc](https://github.com/AlexxIT/go2rtc) speaks Wyze's P2P protocol
  natively** (since v1.9.14). One MIT binary, no bridge, no container, no SDK.
  Video goes directly from camera to Mac over your LAN.
- **VideoToolbox decodes straight to the screen.** Frames go decoder → IOSurface
  → compositor with no copy through app code. A few hundred MB of RAM instead of
  a browser's multiple GB.

Everything is local. After the initial sign-in, streaming never touches the
internet.

## Features

- **Live grid** of 1–12 cameras, always 16:9, letterboxed rather than cropped
- **Setup in a browser** — guided steps that explain each one, no config files
- **Pick your screen** — choose the HDMI display; the wall remembers it
- **Per-site awareness** — cameras at other locations are detected and hidden,
  so the same install works at every site with the same account
- **Real liveness** — stall detection from decoded frames, not from a status
  field that can claim "streaming" while nothing arrives
- **Per-camera isolation** — independent reconnect with capped backoff; one
  failing camera never disturbs another
- **Starts itself** — launchd-supervised, returns after crash, reboot or power cut
- **TV-first** — arrows select, Enter fullscreens, Escape returns
- **Pan/tilt from the couch** — on a fullscreened pan-capable camera, arrows
  move the camera itself: 30° per press left/right, 15° per press up/down.
  Fixed cameras ignore the same keys entirely.

  > **Upgrading an existing install?** Whether a camera can pan is recorded
  > when it is first selected. If you installed Camera Wall before this
  > feature existed, every camera is stuck at "does not pan" until you open
  > the setup dashboard at `http://127.0.0.1:5081` **once** after upgrading and
  > revisit the Cameras step (the "Change cameras" button on an already
  > configured install) — that re-scan is what picks up pan/tilt support per
  > camera. Until you do, the arrow keys do nothing on that camera, silently.

## Requirements

| | |
|---|---|
| Hardware | Apple Silicon Mac (Mac mini recommended), macOS 14+ |
| Build | Xcode Command Line Tools, Go, Node — **no full Xcode** |
| Account | Wyze account with an API ID and API Key |
| Cameras | Any Wyze model go2rtc supports over TUTK — see [compatibility](https://github.com/AlexxIT/go2rtc/blob/master/internal/wyze/README.md) |

Verified on Wyze Cam Pan v3. Most Wyze cameras use TUTK; OG/Gwell models and
some doorbells are not supported (see [Limitations](#limitations)).

## Install

You build it yourself. There are no prebuilt downloads — an unsigned binary from
the internet trips Gatekeeper and deserves your suspicion. Building takes a
couple of minutes and means you can read exactly what you are running.

```bash
xcode-select --install          # if you don't have it
brew install go node            # build-time only

git clone https://github.com/agiprolabs/wyze-camera-wall.git
cd wyze-camera-wall

./scripts/build-app.sh          # fetches go2rtc, builds everything
./scripts/install.sh            # installs and starts
```

Then open **http://127.0.0.1:5081** and follow the setup.

### What you'll need during setup

**An API ID and Key** from the
[Wyze Developer Console](https://developer-api-console.wyze.com/#/apikey/view).
The Key is shown once. These identify the *application*, so your email and
password are still required — everything is stored in the macOS Keychain, never
on disk in plain text.

**Two-factor authentication turned off** on that account. go2rtc cannot answer a
2FA challenge — there is nowhere for it to enter a code. Use a dedicated Wyze
account for the appliance, with your cameras shared to it, and keep 2FA on your
personal account.

**Signing in with Google or Apple?** That won't work — those produce no
credential an API client can use. Use *Forgot password* at wyze.com/login with
the same email to add a password to your existing account; both sign-in methods
work afterwards.

## Running unattended

For the wall to come back by itself after a power cut, macOS needs **automatic
login**, which requires **FileVault off**. That is a real tradeoff, and the
installer reports where you stand rather than changing it for you.

It is defensible for a dedicated appliance holding no personal data — Keychain
items stay encrypted either way — but it is your decision to make deliberately.

The installer also offers to disable sleep and enable restart-after-power-failure.

```bash
./scripts/install.sh --no-power    # skip the sudo step
./scripts/install.sh --uninstall   # clean removal
```

## Multiple locations

Install the same build at each site with the same Wyze account. Each appliance
compares camera addresses against its own network and shows only what it can
reach; cameras elsewhere are marked as belonging to another location and hidden.

Nothing is configured per site. A second location is a plain install.

## Troubleshooting

```bash
~/Library/Application\ Support/CameraWall/bin/rtsp-probe \
  rtsp://127.0.0.1:8554/<camera> 15
```

Decodes a stream headlessly and reports resolution, frame rate, bitrate and
time-to-first-frame. When a tile is dark, this says whether the problem is the
stream or the app.

Logs: `~/Library/Logs/CameraWall/`

Three things that look like faults and are not:

- **First connect takes 30+ seconds.** Wyze P2P discovery is slow on a cold
  start, and RTSP returns 404 until the stream exists. 404 means "still
  connecting".
- **Cameras at another location never connect.** Expected — install there too.
- **`[OOO]` lines in the log.** go2rtc's P2P layer resynchronising. Noisy, but
  streaming is unaffected.

## Limitations

- **TUTK cameras only.** OG/Gwell models and doorbell-lineage hardware are not
  supported. For those, use
  [docker-wyze-bridge](https://github.com/IDisposable/docker-wyze-bridge).
- **2FA must be off** on the account the appliance uses.
- **No recording.** This is a live monitor, not an NVR. go2rtc's RTSP output can
  feed [Frigate](https://frigate.video/) if you want recording and detection.
- **Apple Silicon only.**
- **Not burned in.** Longest verified run is hours, not days.
- **Pan/tilt only on TUTK pan models** (verified on Wyze Cam Pan v3). No
  presets, cruise points, or motion tracking — just the four directions.
  Commands are rate-limited to 250ms and the camera itself ignores a press
  that arrives while it is still moving from the last one, so holding a key
  drops most of the repeats rather than queuing them — deliberately, so the
  camera never lags behind where you stopped pressing. A press is *sent*,
  never *confirmed*: nothing in the TUTK protocol acknowledges movement, so
  there is no feedback if the camera is jammed or at a hard stop.

## Security

- Nothing is exposed to the internet. Every port binds loopback.
- Credentials live in the macOS Keychain; the setup API reports whether a value
  is set, never what it is.
- The setup server binds `127.0.0.1` by default. LAN binding is opt-in and
  requires a token.
- go2rtc's own API is **always** loopback — `GET /api/config` returns stored
  credentials in plaintext to any caller that can reach it.
- For remote viewing, use a VPN (Tailscale, WireGuard). Never port-forward.

## How it works

| Component | Role |
|---|---|
| `go2rtc` | Speaks Wyze P2P, serves RTSP on loopback |
| `camerawall` | Setup wizard, camera selection, supervises go2rtc |
| `CameraWall.app` | Renders the grid; owns no state |

The app writes nothing on purpose: a wall crash-looping on bad configuration has
to be fixable from somewhere other than itself.

The RTSP client is written from scratch — AVFoundation cannot play RTSP — and
handles the parts that actually break: FU-A fragment reassembly, sequence gaps,
mid-stream resolution changes, and server-assigned interleaved channels.

The bundled `go2rtc` is **patched, not stock**: upstream has no way to send a
pan/tilt command over an already-open Wyze P2P session, so
[`patches/0001-wyze-ptz.patch`](patches/0001-wyze-ptz.patch) adds one, applied
by `scripts/fetch-go2rtc.sh` at build time. See
[the design spec](docs/superpowers/specs/2026-08-26-ptz-directional-controls-design.md)
for why, and `internal/ptz` for the rate limiter that sits in front of it on
the Camera Wall side.

## Documentation

| | |
|---|---|
| [BUILDING.md](docs/BUILDING.md) | toolchain, signing, release packaging |
| [CREDENTIALS.md](docs/CREDENTIALS.md) | Wyze auth, Google sign-in, 2FA |
| [CAMERAS.md](docs/CAMERAS.md) | transports, sites, outage behaviour |
| [GOTCHAS.md](docs/GOTCHAS.md) | things that cost real debugging time |
| [PLAN.md](docs/PLAN.md) | build phases and status |

## Credits

Built on **[go2rtc](https://github.com/AlexxIT/go2rtc)** by
[@AlexxIT](https://github.com/AlexxIT), with the Wyze P2P source contributed by
[@seydx](https://github.com/seydx). That work is what makes this possible —
without it there is no local Wyze video at all.

Thanks also to [IDisposable](https://github.com/IDisposable/docker-wyze-bridge)
and [mrlt8](https://github.com/mrlt8/docker-wyze-bridge), whose bridge this
project used before go2rtc gained native Wyze support, and which remains the
right choice for camera families go2rtc does not cover.

## Licence

MIT — see [LICENSE](LICENSE). Bundles go2rtc, also MIT. No AGPL code.

Wyze is a trademark of Wyze Labs, Inc. This project is not affiliated with,
endorsed by, or supported by them, and contains no Wyze source code.
