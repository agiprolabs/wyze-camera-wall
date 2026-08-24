# Native port notes

Findings from actually building and running `IDisposable/docker-wyze-bridge` as
`darwin/arm64` outside a container. These are the deltas between what the
container guarantees and what we must arrange ourselves.

**Verified on:** Apple M4, macOS 26.1, Go 1.27.0, bridge `v4.5.0`
(`da56b956b9bfb8f426f8c2efda71f8f2851e76b8`), go2rtc `1.9.14`.

## The headline: it builds and runs unpatched

All three binaries compiled `darwin/arm64` on the first attempt with **no
source changes**:

```text
wyze-bridge   11M  arm64
gwell-proxy  6.3M  arm64
go2rtc        18M  arm64   (upstream release artifact)
```

The bridge starts, spawns go2rtc as a child, serves its WebUI and REST API on
:5080, and go2rtc listens on RTSP :8554 and its own API on :1984. This
retires the largest risk in PRD V4 §14.

## 1. Helper binary resolution — the one real gotcha

The container puts everything in `/usr/local/bin`. We don't have that luxury,
and **each helper resolves differently**:

| Helper | Lookup order | Env override |
|---|---|---|
| `go2rtc` | `./go2rtc` (cwd) → `/usr/local/bin/go2rtc` → `/usr/bin/go2rtc` → `$PATH` | **none** |
| `gwell-proxy` | `$GWELL_BINARY` → `$PATH` → `/usr/local/bin/gwell-proxy` → `./gwell-proxy` | `GWELL_BINARY` |
| `ffmpeg` | `$PATH` only | **none** |

`go2rtc` having no override is the binding constraint. Consequently the app
**must** spawn `wyze-bridge` with:

- **working directory set to the helpers directory** (so `./go2rtc` resolves), and
- **the helpers directory prepended to `PATH`** (belt and braces, plus `ffmpeg`), and
- `GWELL_BINARY` set explicitly.

Get this wrong and the bridge dies immediately with:

```text
fatal  start go2rtc: exec: "go2rtc": executable file not found in $PATH
```

which reads like a packaging failure rather than a cwd problem.

`scripts/run-bridge.sh` encodes all three. The Swift helper supervisor must do
the same — see PRD V4 §4.4.

## 2. ffmpeg must be on the child's PATH

`exec.Command("ffmpeg", ...)` with no override, in both the recording manager
and the Gwell stream path. For dev we fall back to Homebrew; for the appliance,
vendor a static arm64 ffmpeg into `Contents/Helpers/` so a `brew upgrade`
cannot change the video path and so it works for a `CameraWall` user with no
`/opt/homebrew` on PATH (PRD V4 §3.3).

## 3. Container-absolute default paths must be overridden

Defaults are container paths that don't exist on macOS:

```text
RECORD_PATH     /media/recordings/{cam_name}/%Y/%m/%d
SNAPSHOT_PATH   /media/snapshots/{cam_name}/%Y-%m-%d
STATE_DIR       /config
```

Override all of them under `~/Library/Application Support/CameraWall/`.
`STATE_DIR` is the important one — it holds both `wyze-bridge.state.json`
(persisted auth, so a reboot resumes on a refreshed token) **and** the
generated `go2rtc.yaml`.

## 4. Issue IDs are namespaced

PRD V4 §4.3 and Appendix A refer to the `auth` issue. The wire format is
namespaced, and carries more structure than the docs imply:

```json
{"ID":"wyzeapi/auth","Severity":"error","Scope":"auth","Camera":"",
 "Message":"Wyze API authentication failed — bridge can't talk to the cloud",
 "Detail":"..."}
```

Map on **`Scope`**, not `ID` — `Scope` is the stable, un-namespaced field, and
`Camera` is populated for per-camera issues (e.g. chronic). Update the app's
issue mapping accordingly.

## 5. Auth failure degrades gracefully

With bad or absent credentials the bridge does **not** exit. It logs the
failure, starts go2rtc with no streams, serves `/api/health` with the issue
set, and returns `[]` from `/api/cameras`. Good behaviour for us: the app can
come up, render its "no cameras / auth failed" state, and recover on its own
once credentials are fixed — no supervision special-case needed.

Note the upstream error text appends *"Wyze cloud internal error; usually
transient. Retry."* to genuine credential rejections (`code=1000 Invalid
credentials`). **Don't surface that verbatim** — it tells the operator to wait
when they actually need to fix their API key.

## 6. Reported version disagrees with the tag

Tag `v4.5.0` reports `"version":"4.0-beta"` — the version string isn't wired
to the release tag. Trust `build-provenance.json`, not the bridge's self-report,
and have `diagnostics.sh` display the provenance file.

## 7. Gwell is correctly conditional

With no OG cameras present:

```text
GWELL_ENABLED=true but no OG-style Gwell cameras discovered; skipping gwell-proxy
```

So bundling `gwell-proxy` is harmless when unused, and the ffmpeg requirement
it carries only bites if such a camera actually exists.

## 8. go2rtc assigns interleaved RTSP channels, and ignores your request

An RTSP client does **not** choose its interleaved channels. go2rtc allocates
them by track index and returns the assignment in the SETUP response:

```text
C: Transport: RTP/AVP/TCP;unicast;interleaved=0-1     <- what we asked for
S: Transport: RTP/AVP/TCP;unicast;interleaved=2-3     <- what we got
```

Wyze streams carry audio as track 0 and video as track 1, so **video arrives on
channel 2**. A client that assumes channel 0 reads the audio channel, decodes
nothing, and reports a perfectly healthy session — RTSP connects, PLAY
succeeds, the state machine says "streaming", and the tile stays black forever.

Always parse `interleaved=` from the SETUP response and filter on that channel.

This is also a warning about synthetic fixtures: `scripts/dev-testcam.sh`
generates video-only streams, so video lands on channel 0 and the bug is
invisible. It only appeared against a real camera. Fixtures that are simpler
than production hide production's bugs — the test camera now exists alongside
real-camera testing, not instead of it.

## 9. Wyze streams renegotiate resolution mid-stream

A real camera opened at 640×360 and switched to 1920×1080 a moment later:

```text
[format] 640x360
[format] 1920x1080
```

So the format description cannot be built once from SDP `sprop-parameter-sets`
and kept forever. In-band SPS/PPS on keyframes must be honoured and the format
description rebuilt when a parameter set actually changes — but only then, or a
camera that repeats SPS/PPS every keyframe (most do) churns the decoder.

## Open, pending credentials

- TOTP unattended login (PRD V4 §4.1) — unverified until a 2FA account is wired up.
- Camera discovery and per-camera transport families (PRD V4 §5.2).
- Whether `config_errors: 1` persists once auth succeeds, or is an artifact of
  the failed-login state.
