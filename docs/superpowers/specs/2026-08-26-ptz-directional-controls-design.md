# Directional camera controls (PTZ)

**Date:** 2026-08-26
**Status:** approved, not implemented
**Scope:** pan/tilt for pannable Wyze cameras, driven from the wall app

## Problem

The wall renders cameras and nothing else. A Pan v3 pointed the wrong way has
to be corrected from the Wyze app on a phone, which means the appliance is not
self-sufficient for the one adjustment people actually want to make at a screen.

## Why not the cloud API

The obvious path — Wyze's cloud `run_action` endpoint, which `camerawall`
could call today using the credentials already in the Keychain — cannot pan.
Verified against `docker-wyze-bridge`:

- Every rotation command is local TUTK: `K11000SetRotaryByDegree`,
  `K11002SetRotaryByAction`, `K11004ResetRotatePosition`, `K11018SetPTZPosition`.
- `api.py:run_action` takes an `action_key` for discrete actions only —
  siren, floodlight, power. There is no directional key.

Home Assistant's Wyze integration has the same gap for the same reason.
Directional control requires the TUTK command channel, and in this
architecture only go2rtc holds one.

Two rejected alternatives:

- **Revive the deleted `wyze-bridge` helper** (removed in 4ab9ceb). Works, but
  opens a second TUTK session per camera. P2P discovery is the documented
  30-second cold start, so commands would land seconds late — and it
  reintroduces the architecture the project deliberately removed.
- **Drive TUTK from `camerawall` directly** using `go2rtc/pkg/tutk` as a
  library. `Conn.WriteCommand` and `HL()` are exported, but the Wyze auth
  handshake (`doKAuth`) is not, and it is still a second session with the same
  latency problem.

## Decisions

| Question | Decision |
|---|---|
| Input model | Arrows pan **in fullscreen only**; grid mode unchanged |
| Pan feel | One step per keypress, rate-limited; no continuous rotation |
| Capability | Model allowlist, silent no-op for non-pannable cameras |
| Control path | App → `camerawall` (5081) → forked go2rtc (1984) |
| Fork strategy | Patch file against a pinned upstream tag, not a source fork |

## Architecture

```text
CameraWall.app
   |  POST /api/cameras/{id}/ptz  {"dir":"left"}
   v
camerawall :5081        allowlist · rate limit · single-flight · logging
   |  POST /api/wyze/ptz?src=<stream>&dir=left
   v
go2rtc :1984 (patched)  K11002 on the LIVE TUTK session
   v
camera
```

The app remains a thin renderer that knows only 5081. All policy lives in Go,
next to the camera store that already holds model and site information.
go2rtc's API stays loopback-only — `GET /api/config` returns credentials in
plaintext, so nothing about this may widen its binding.

## Component 1 — the go2rtc patch

Pinned at v1.9.14 (already the pinned version). Distributed as
`patches/0001-wyze-ptz.patch`, applied to a fetched source tarball. A patch
file rather than a fork: smallest thing to rebase on a version bump, and
upstreaming is `git format-patch`.

### `pkg/wyze/client.go`

```go
KCmdSetRotaryByAction     = 11002
KCmdSetRotaryByActionResp = 11003

// Directions, matching the wire encoding: horizontal 1=left 2=right,
// vertical 1=up 2=down, speed 1..9 (5 is what the Wyze app sends).
func (c *Client) buildK11002(h, v, speed byte) []byte {
	b := make([]byte, 19)
	copy(b, "HL")
	b[2] = 5
	binary.LittleEndian.PutUint16(b[4:], KCmdSetRotaryByAction)
	binary.LittleEndian.PutUint16(b[6:], 3) // payload len
	b[16], b[17], b[18] = h, v, speed
	return b
}

func (c *Client) Rotate(h, v byte) error {
	c.ctrlMu.Lock()
	defer c.ctrlMu.Unlock()
	_, err := c.conn.WriteAndWaitIOCtrl(
		c.buildK11002(h, v, 5), c.matchHL(KCmdSetRotaryByActionResp), 5*time.Second)
	return err
}
```

Header layout follows `buildK10056` exactly (16-byte HL header, payload at
b[16:]); payload is the 3 bytes `docker-wyze-bridge` encodes for K11002.

`ctrlMu` is new and guards **all** ioctl writes, not just PTZ — today
`SetResolution`, `StartVideo`, `StartAudio` and `StartIntercom` share the
channel with no serialisation because nothing calls them concurrently. PTZ
breaks that assumption.

### `pkg/wyze/producer.go`

```go
func (p *Producer) PTZ(h, v byte) error { return p.client.Rotate(h, v) }
```

### `internal/wyze/wyze.go`

Register alongside the existing handler at line 39:

```go
api.HandleFunc("api/wyze/ptz", apiPTZ)
```

`apiPTZ` resolves the stream by name, finds its producer, type-asserts to
`*wyze.Producer`, calls `PTZ`. No global registry needed. If the `streams`
package does not expose producers usably, fall back to a package-level
`map[mac]*Producer` in `pkg/wyze`, registered on `Start` and removed on `Stop`.

**Unverified:** whether the camera replies K11003. `docker-wyze-bridge`
assumes `code+1` by convention. If real hardware sends nothing, degrade to a
fire-and-forget `conn.WriteCommand` rather than blocking 5s per keypress.
Resolve this on hardware before finalising `Rotate`.

## Component 2 — camerawall

**Endpoint:** `POST /api/cameras/{id}/ptz`, body `{"dir":"left|right|up|down"}`

| Status | Meaning |
|---|---|
| 204 | accepted and sent |
| 409 | dropped (rate limit, or a command already in flight) |
| 404 | unknown camera |
| 501 | camera is not pannable |
| 502 | go2rtc rejected or timed out |

**Policy, all server-side:**

- **Allowlist.** `internal/cameras` gains a `Pannable bool`, derived from the
  model string at discovery via `Source.Parts()`. Derived, never persisted —
  a stale stored capability would outlive a camera swap.
- **Rate limit.** At most one command per camera per 150ms. macOS key repeat
  fires 10–15/sec; unthrottled that is a flood on the video channel.
- **Single-flight.** A command already in flight causes the next to be dropped
  (409), not queued. A queue turns a stuck key into minutes of drift.

## Component 3 — the wall app

- `WallCamera` gains `pannable: Bool`, served by `/wall`.
- `main.swift:157` `keyDown`: when `fullscreenIndex != nil`, arrows call
  `WallModel.ptz(...)` instead of `move(by:)`. Grid mode untouched. Enter and
  Escape unchanged.
- The POST is fire-and-forget on a background task. It must never block the
  render loop, and its result must never change what is drawn.
- **The fullscreen auto-return timer resets on each pan.** Otherwise the
  `fullscreenTimeout` fires mid-adjustment and drops the operator back to the
  grid.

## Error handling

Nobody is standing at this screen. The governing rule: **a failed pan changes
nothing visible.**

- No alerts, no modals, no error overlays, ever.
- Failures are logged to `~/Library/Logs/CameraWall/` and dropped.
- A PTZ failure must never tear down or restart a stream. If the ioctl write
  errors, the producer's existing reconnect logic owns recovery; PTZ does not
  participate.
- Non-pannable cameras: arrows do nothing at all. Silent by choice — an error
  indicator on a wall-mounted TV is noise nobody can act on.

## Build and provenance

`scripts/fetch-go2rtc.sh` gains a build path: fetch the v1.9.14 source tarball,
apply the patch, `go build`. `go2rtc-provenance.json` records the upstream tag
**and** the patch SHA, so a built binary stays traceable.

Costs to state honestly in the docs:

- Building go2rtc pulls its full module graph (pion et al.) — a slower and
  heavier first build than downloading a release zip.
- The comment at the top of `fetch-go2rtc.sh` ("nothing to compile — which is
  what lets Camera Wall install without Go, Node, Homebrew or Xcode") becomes
  wrong for builders. Release-tarball consumers are unaffected; fix the comment
  rather than leaving it to mislead.
- `THIRD-PARTY-LICENSES.md` should note that go2rtc is patched, not stock.

## Testing

**Unit (Go):**
- `buildK11002` byte layout against golden bytes derived from
  `docker-wyze-bridge`'s known-good encoding — the highest-value test here,
  because a wrong offset fails silently on hardware.
- Model allowlist: pannable and non-pannable models, unknown model.
- Rate limiter and single-flight: burst of 20 commands yields 1 sent, 19 × 409.

**Integration:** endpoint contract for each status code with go2rtc stubbed.

**Manual, on hardware — the test that decides whether this ships:** a Pan v3 on
the real wall. Pan in all four directions while streaming; confirm with
`rtsp-probe` that the video session does not stall, drop frames, or reconnect
during or after a burst of commands.

## Non-goals

Cruise points, presets, motion tracking, reset-to-home, zoom. Cloud controls
(siren, spotlight, privacy mode) are a separate feature and a separate
decision — deliberately not bundled here.

## Risks

| Risk | Mitigation |
|---|---|
| PTZ command stalls the shared video session | `ctrlMu`, single-flight, rate limit; hardware test is the gate |
| K11003 response never arrives | Verify on hardware; degrade to fire-and-forget |
| Upstream bump breaks the patch | Pinned version, single small patch, upstream PR in parallel |
| Allowlist misses a pannable model | Accepted for v1; the setup-UI override was considered and deferred |

## Rollback

Revert `fetch-go2rtc.sh` to the download path and drop the patch. `Pannable`
is derived from the camera model, not from the patch, so pannable cameras are
still marked pannable and the camerawall endpoint still accepts their
requests — it just calls a stock go2rtc that no longer has `/api/wyze/ptz`,
so every press gets a 502 back from camerawall (and a log line) instead of a
501. The wall stays visually inert either way, which is what matters: no
frames are lost and no camera moves.
