# Directional Camera Controls (PTZ) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let an operator pan and tilt a fullscreened Wyze camera with the arrow keys, using the TUTK session go2rtc already holds.

**Architecture:** A patch to a pinned go2rtc source build adds a K11002 rotate command and a `POST api/wyze/ptz` endpoint. `camerawall` owns all policy (model allowlist, rate limit, single-flight) and exposes `POST /api/cameras/{id}/ptz`. The wall app posts fire-and-forget when arrows are pressed in fullscreen.

**Tech Stack:** Go 1.25 (stdlib only), Swift 5 / AppKit, bash build scripts.

**Spec:** `docs/superpowers/specs/2026-08-26-ptz-directional-controls-design.md`

## Global Constraints

- Go module is `github.com/jonathanowens/camerawall`, Go 1.25, **stdlib only** — do not add dependencies.
- go2rtc pinned at **v1.9.14**. Do not bump it in this work.
- go2rtc's API stays bound to loopback. Nothing here may widen it.
- Never log credentials, and never log the contents of a go2rtc config response.
- Swift tests run via `scripts/test.sh` (plain `swiftc`, **not** SwiftPM — SwiftPM cannot build on a CommandLineTools-only machine; see `docs/BUILDING.md`).
- The repo currently has **no Go tests**. Task 1 adds the runner; every later Go task uses it.
- A failed PTZ command must never produce a user-visible error and must never tear down a stream.
- `curl`/`wget` are blocked by this repo's CLAUDE.md routing rules. For HTTP probes use `ctx_execute(language: "javascript", code: "const r = await fetch(...)")`.

## Deviation from the spec (accepted)

The spec says camera pannability is "derived at discovery, never persisted".
`Service.WallCameras()` builds from `Settings.Cameras` (persisted
`CameraSelection`), which carries no model string, so nothing is available to
derive from at wall-serve time.

**Resolution:** persist `Model` on `CameraSelection`; derive `Pannable` from it
on every read. This preserves the spec's actual intent — no stored *verdict*,
so an allowlist change takes effect without re-running setup — while making it
implementable. Existing `settings.json` files predate the field, so Task 3 adds
a backfill.

---

### Task 1: Build go2rtc from source, unpatched

Prove the source-build path produces a working binary **before** any patch
exists, so a later failure is unambiguously the patch's fault.

**Files:**
- Modify: `scripts/fetch-go2rtc.sh`
- Create: `patches/.gitkeep`
- Modify: `docs/BUILDING.md`

**Interfaces:**
- Consumes: nothing.
- Produces: `.build/bin/go2rtc` built from source; `.build/bin/go2rtc-provenance.json` containing `{"tag","commit","patches":[],"builtAt"}`.

- [ ] **Step 1: Add the source-build path to `scripts/fetch-go2rtc.sh`**

Replace the download block (the `curl`/`unzip`/`install` sequence) with this,
keeping the existing `VERSION`, `ROOT`, `OUT`, `log`, `die` and arm64 guard:

```bash
SRC_URL="https://github.com/AlexxIT/go2rtc/archive/refs/tags/v${VERSION}.tar.gz"
PATCHES="$ROOT/patches"

command -v go >/dev/null || die "Go is required to build go2rtc (brew install go)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

log "downloading go2rtc v$VERSION source"
# NOTE: this script is not agent-run; curl here is the build toolchain, not an
# agent HTTP call.
curl --fail --location --progress-bar "$SRC_URL" -o "$tmp/src.tar.gz" \
  || die "source download failed: $SRC_URL"

mkdir -p "$tmp/src"
tar -xzf "$tmp/src.tar.gz" -C "$tmp/src" --strip-components=1

applied=()
shopt -s nullglob
for p in "$PATCHES"/*.patch; do
  log "applying $(basename "$p")"
  git -C "$tmp/src" apply --whitespace=nowarn "$p" \
    || die "patch failed to apply: $(basename "$p") (upstream may have moved)"
  applied+=("$(basename "$p"):$(shasum -a 256 "$p" | cut -d' ' -f1)")
done
shopt -u nullglob

log "building go2rtc (this pulls the full module graph on first run)"
( cd "$tmp/src" && CGO_ENABLED=0 go build -trimpath -o "$OUT/go2rtc" . ) \
  || die "go build failed"

printf '{\n  "tag": "v%s",\n  "source": "%s",\n  "patches": [%s],\n  "builtAt": "%s"\n}\n' \
  "$VERSION" "$SRC_URL" \
  "$(printf '"%s",' "${applied[@]}" | sed 's/,$//')" \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  > "$OUT/go2rtc-provenance.json"
```

Also fix the stale header comment. Replace:

```
# go2rtc (MIT, github.com/AlexxIT/go2rtc) does the actual work: it speaks
# Wyze's P2P protocol natively and serves RTSP on loopback. It publishes macOS
# arm64 builds, so there is nothing to compile — which is what lets Camera Wall
# install without Go, Node, Homebrew or Xcode.
```

with:

```
# go2rtc (MIT, github.com/AlexxIT/go2rtc) does the actual work: it speaks
# Wyze's P2P protocol natively and serves RTSP on loopback. We build it from
# a pinned source tag rather than downloading a release, because Camera Wall
# patches it to expose pan/tilt over the live TUTK session (see
# patches/ and docs/superpowers/specs/2026-08-26-ptz-directional-controls-design.md).
# Building requires Go. Installing from a release tarball still does not.
```

- [ ] **Step 2: Create the patches directory**

```bash
mkdir -p patches && touch patches/.gitkeep
```

- [ ] **Step 3: Build and verify it runs**

```bash
FORCE=1 ./scripts/fetch-go2rtc.sh
.build/bin/go2rtc --version
cat .build/bin/go2rtc-provenance.json
```

Expected: a version line for 1.9.14, and provenance JSON with `"patches": []`.

- [ ] **Step 4: Verify streaming still works**

Start the appliance as usual, then confirm a camera still decodes:

```bash
~/Library/Application\ Support/CameraWall/bin/rtsp-probe rtsp://127.0.0.1:8554/<camera> 15
```

Expected: resolution, frame rate and time-to-first-frame reported, same as
before this change. If this fails, stop — the source build is wrong and no
patch will fix it.

- [ ] **Step 5: Update `docs/BUILDING.md`**

Add a short subsection under the build steps stating: go2rtc is now built from
the pinned v1.9.14 source tag with patches from `patches/` applied; the first
build downloads go2rtc's full module graph and is slow; `go2rtc-provenance.json`
records the tag and the SHA-256 of each applied patch.

- [ ] **Step 6: Commit**

```bash
git add scripts/fetch-go2rtc.sh patches/.gitkeep docs/BUILDING.md
git commit -m "build: build go2rtc from pinned source instead of a release zip"
```

---

### Task 2: The go2rtc patch — K11002 rotate

**Files:**
- Create: `patches/0001-wyze-ptz.patch` (generated, not hand-written)
- Test: `pkg/wyze/ptz_test.go` *inside the patched tree*, carried by the patch

**Interfaces:**
- Consumes: Task 1's source build.
- Produces: `POST http://127.0.0.1:1984/api/wyze/ptz?src=<stream>&dir=<left|right|up|down>` → 200 on success, 400 on bad direction, 404 on unknown stream, 502 on camera error.

- [ ] **Step 1: Get a working tree to patch**

```bash
mkdir -p /tmp/go2rtc-work && cd /tmp/go2rtc-work
curl -fL https://github.com/AlexxIT/go2rtc/archive/refs/tags/v1.9.14.tar.gz | tar -xz --strip-components=1
git init -q && git add -A && git commit -qm base
```

- [ ] **Step 2: Write the failing golden-bytes test**

Create `pkg/wyze/ptz_test.go`:

```go
package wyze

import (
	"bytes"
	"testing"
)

// Golden bytes: 16-byte HL header + 3-byte payload, matching the K11002
// encoding in docker-wyze-bridge (horizontal, vertical, speed).
func TestBuildK11002(t *testing.T) {
	c := &Client{}
	tests := []struct {
		name    string
		h, v    byte
		wantPay [3]byte
	}{
		{"left", 1, 0, [3]byte{1, 0, 5}},
		{"right", 2, 0, [3]byte{2, 0, 5}},
		{"up", 0, 1, [3]byte{0, 1, 5}},
		{"down", 0, 2, [3]byte{0, 2, 5}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			b := c.buildK11002(tt.h, tt.v, 5)
			if len(b) != 19 {
				t.Fatalf("length = %d, want 19", len(b))
			}
			if !bytes.Equal(b[:2], []byte("HL")) {
				t.Errorf("magic = %q, want HL", b[:2])
			}
			if b[2] != 5 {
				t.Errorf("version = %d, want 5", b[2])
			}
			if got := uint16(b[4]) | uint16(b[5])<<8; got != KCmdSetRotaryByAction {
				t.Errorf("cmd = %d, want %d", got, KCmdSetRotaryByAction)
			}
			if got := uint16(b[6]) | uint16(b[7])<<8; got != 3 {
				t.Errorf("payload len = %d, want 3", got)
			}
			if got := [3]byte{b[16], b[17], b[18]}; got != tt.wantPay {
				t.Errorf("payload = %v, want %v", got, tt.wantPay)
			}
		})
	}
}

func TestBuildK11002ClampsSpeed(t *testing.T) {
	c := &Client{}
	// docker-wyze-bridge clamps out-of-range speed to 5.
	if b := c.buildK11002(1, 0, 0); b[18] != 5 {
		t.Errorf("speed 0 -> %d, want 5", b[18])
	}
	if b := c.buildK11002(1, 0, 12); b[18] != 5 {
		t.Errorf("speed 12 -> %d, want 5", b[18])
	}
}
```

- [ ] **Step 3: Run it to verify it fails**

Run: `cd /tmp/go2rtc-work && go test ./pkg/wyze/ -run TestBuildK11002 -v`
Expected: FAIL — `c.buildK11002 undefined` and `KCmdSetRotaryByAction undefined`.

- [ ] **Step 4: Add the command constants**

In `pkg/wyze/client.go`, in the `const` block that already holds
`KCmdSetResolution = 10056`, add:

```go
	KCmdSetRotaryByAction     = 11002
	KCmdSetRotaryByActionResp = 11003
```

- [ ] **Step 5: Add the builder**

In `pkg/wyze/client.go`, next to `buildK10056`:

```go
// buildK11002 encodes SetRotaryByAction: horizontal 1=left 2=right,
// vertical 1=up 2=down, speed 1..9 (the Wyze app sends 5). Header layout
// matches buildK10056 — 16-byte HL header, payload at b[16:].
func (c *Client) buildK11002(h, v, speed byte) []byte {
	if speed < 1 || speed > 9 {
		speed = 5
	}
	b := make([]byte, 19)
	copy(b, "HL")                                               // magic
	b[2] = 5                                                    // version
	binary.LittleEndian.PutUint16(b[4:], KCmdSetRotaryByAction) // 11002
	binary.LittleEndian.PutUint16(b[6:], 3)                     // payload len
	b[16], b[17], b[18] = h, v, speed
	return b
}
```

- [ ] **Step 6: Run the test to verify it passes**

Run: `cd /tmp/go2rtc-work && go test ./pkg/wyze/ -run TestBuildK11002 -v`
Expected: PASS, both tests.

- [ ] **Step 7: Add the control-channel mutex**

PTZ is the first thing that can write an ioctl concurrently with streaming
setup. In `pkg/wyze/client.go`, add to the `Client` struct:

```go
	ctrlMu sync.Mutex // serialises ioctl writes; PTZ can race SetResolution
```

Add `"sync"` to that file's imports if absent. Then wrap the existing ioctl
writers — `SetResolution`, `StartVideo`, `StartAudio`, `StartIntercom`,
`StopIntercom` — each with:

```go
	c.ctrlMu.Lock()
	defer c.ctrlMu.Unlock()
```

as the first lines of the function body.

- [ ] **Step 8: Add `Rotate` and `Producer.PTZ`**

In `pkg/wyze/client.go`:

```go
// Rotate nudges a pan/tilt camera one step. Safe to call while streaming:
// the command rides the control channel of the existing session.
func (c *Client) Rotate(h, v byte) error {
	c.ctrlMu.Lock()
	defer c.ctrlMu.Unlock()
	_, err := c.conn.WriteAndWaitIOCtrl(
		c.buildK11002(h, v, 5), c.matchHL(KCmdSetRotaryByActionResp), 2*time.Second)
	return err
}
```

In `pkg/wyze/producer.go`:

```go
// PTZ moves the camera. Errors are returned, never fatal to the stream.
func (p *Producer) PTZ(h, v byte) error { return p.client.Rotate(h, v) }
```

- [ ] **Step 9: Add the API endpoint**

In `internal/wyze/wyze.go`, below the existing `api.HandleFunc("api/wyze", apiWyze)`:

```go
	api.HandleFunc("api/wyze/ptz", apiPTZ)
```

And the handler:

```go
var ptzDirs = map[string][2]byte{
	"left":  {1, 0},
	"right": {2, 0},
	"up":    {0, 1},
	"down":  {0, 2},
}

func apiPTZ(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	hv, ok := ptzDirs[r.URL.Query().Get("dir")]
	if !ok {
		http.Error(w, "bad direction", http.StatusBadRequest)
		return
	}

	stream := streams.Get(r.URL.Query().Get("src"))
	if stream == nil {
		http.Error(w, "stream not found", http.StatusNotFound)
		return
	}

	for _, prod := range stream.Producers() {
		wp, ok := prod.(*wyze.Producer)
		if !ok {
			continue
		}
		if err := wp.PTZ(hv[0], hv[1]); err != nil {
			http.Error(w, err.Error(), http.StatusBadGateway)
			return
		}
		w.WriteHeader(http.StatusOK)
		return
	}
	http.Error(w, "no wyze producer for stream", http.StatusNotFound)
}
```

**If `streams.Get(...).Producers()` does not exist or does not expose the
producer**, fall back to a registry instead: add to `pkg/wyze/producer.go` a
package-level `var producers sync.Map // mac -> *Producer`, store on
`NewProducer` keyed by the `mac` query parameter of the source URL, delete in
`Stop`/`Close`, and have `apiPTZ` look up by MAC instead of stream name. If you
take the fallback, the camerawall client in Task 4 must send `mac=` rather
than `src=` — update it to match.

- [ ] **Step 10: Verify it compiles and all wyze tests pass**

Run: `cd /tmp/go2rtc-work && go build ./... && go test ./pkg/wyze/ -v`
Expected: build succeeds, tests PASS.

- [ ] **Step 11: Generate the patch**

```bash
cd /tmp/go2rtc-work
git add -A && git commit -qm "wyze: expose pan/tilt (K11002) over the live session"
git format-patch -1 --stdout > "$OLDPWD/patches/0001-wyze-ptz.patch"
```

- [ ] **Step 12: Rebuild through the real script and verify the patch applies**

```bash
FORCE=1 ./scripts/fetch-go2rtc.sh
cat .build/bin/go2rtc-provenance.json   # patches[] now lists 0001-wyze-ptz.patch + sha
```

Expected: build succeeds, provenance lists the patch.

- [ ] **Step 13: HARDWARE PROBE — does the camera answer K11003?**

This decides the final shape of `Rotate`. With the appliance running and a Pan
v3 streaming, send one command (`curl` is blocked for agents — use the sandbox):

```javascript
// ctx_execute(language: "javascript", code: ...)
const r = await fetch('http://127.0.0.1:1984/api/wyze/ptz?src=<stream>&dir=left', {method:'POST'});
console.log(r.status, await r.text());
```

- **Camera moves, request returns quickly (200):** K11003 arrives. Keep `Rotate` as written. Done.
- **Camera moves, request takes ~2s then errors:** the camera does not reply.
  Change `Rotate` to fire-and-forget and regenerate the patch:

```go
func (c *Client) Rotate(h, v byte) error {
	c.ctrlMu.Lock()
	defer c.ctrlMu.Unlock()
	return c.conn.WriteCommand(magicIOCtrl, c.buildK11002(h, v, 5))
}
```

  (Use whatever ctrl-type constant `WriteAndWaitIOCtrl` passes internally —
  read its body in `pkg/tutk/conn.go` and mirror it.) Re-run Step 10–12.
- **Camera does not move at all:** stop and report. The byte layout or the
  command choice is wrong; do not proceed to Task 3.

- [ ] **Step 14: Commit**

```bash
git add patches/0001-wyze-ptz.patch
git commit -m "feat: patch go2rtc to expose pan/tilt over the live TUTK session"
```

---

### Task 3: Pannability allowlist and model persistence

**Files:**
- Create: `internal/cameras/pannable.go`
- Create: `internal/cameras/pannable_test.go`
- Modify: `internal/cameras/store.go` (the `Camera` struct, ~line 44)
- Modify: `internal/setup/service.go` (`CameraSelection` ~line 47, `Discover`, `SelectCameras`, `WallCameras`)
- Modify: `scripts/test.sh`

**Interfaces:**
- Consumes: nothing from earlier tasks.
- Produces: `cameras.Pannable(model string) bool`; `cameras.Camera.Pannable bool` serialised as `pannable`; `setup.CameraSelection.Model string` serialised as `model`.

- [ ] **Step 1: Add a Go test runner to `scripts/test.sh`**

The repo has no Go tests yet. Append before the Swift section:

```bash
echo "==> go test"
( cd "$ROOT" && go test ./... )
```

- [ ] **Step 2: Write the failing allowlist test**

Create `internal/cameras/pannable_test.go`:

```go
package cameras

import "testing"

func TestPannable(t *testing.T) {
	tests := []struct {
		model string
		want  bool
	}{
		{"HL_PAN3", true},          // Cam Pan v3
		{"HL_PAN2", true},          // Cam Pan v2
		{"WYZECP1_JEF", true},      // Cam Pan v1
		{"HL_PANP", true},          // Cam Pan Pro
		{"hl_pan3", true},          // case-insensitive
		{"  HL_PAN3  ", true},      // whitespace-tolerant
		{"WYZE_CAKP2JFUS", false},  // Cam v3, fixed
		{"HL_CAM4", false},         // Cam v4, fixed
		{"HL_CFL2", false},         // Floodlight v2, fixed
		{"GW_BE1", false},          // doorbell
		{"", false},                // unknown
		{"SOMETHING_NEW", false},   // unknown models are not pannable
	}
	for _, tt := range tests {
		if got := Pannable(tt.model); got != tt.want {
			t.Errorf("Pannable(%q) = %v, want %v", tt.model, got, tt.want)
		}
	}
}
```

- [ ] **Step 3: Run it to verify it fails**

Run: `go test ./internal/cameras/ -run TestPannable -v`
Expected: FAIL — `undefined: Pannable`.

- [ ] **Step 4: Implement the allowlist**

Create `internal/cameras/pannable.go`:

```go
package cameras

import "strings"

// Pannable reports whether a model has a pan/tilt motor.
//
// An allowlist, deliberately: an unknown model does nothing when the arrows
// are pressed, which is the safe failure on a screen nobody is standing at.
// Same heuristic-over-a-moving-target caveat as TransportFor — the
// authoritative answer is what the camera does, and docs/CAMERAS.md records
// what was actually observed.
func Pannable(model string) bool {
	m := strings.ToUpper(strings.TrimSpace(model))
	switch {
	case m == "":
		return false
	case strings.HasPrefix(m, "HL_PAN"):    // Cam Pan v2, v3, Pan Pro
		return true
	case strings.HasPrefix(m, "WYZECP1"):   // Cam Pan v1
		return true
	default:
		return false
	}
}
```

- [ ] **Step 5: Run the test to verify it passes**

Run: `go test ./internal/cameras/ -run TestPannable -v`
Expected: PASS.

- [ ] **Step 6: Add `Pannable` to the wall-facing camera**

In `internal/cameras/store.go`, in the `Camera` struct, after `Audio`:

```go
	Pannable bool `json:"pannable"`
```

- [ ] **Step 7: Persist the model**

In `internal/setup/service.go`, add to `CameraSelection`:

```go
	Model string `json:"model"`
```

In `SelectCameras`, the loop currently reads `_, mac, _ := src.Parts()`. Change
it to capture the model and store it:

```go
		model, mac, _ := src.Parts()
		name := go2rtc.StreamName(src.Name)
		on := selected[mac]

		s.settings.Cameras[mac] = CameraSelection{
			MAC: mac, StreamName: name, Name: strings.TrimSpace(src.Name),
			Model: model,
			Enabled: on, Order: order, Aspect: "cover",
		}
```

- [ ] **Step 8: Derive `Pannable` when serving the wall**

In `WallCameras()`, add to the `cameras.Camera` literal:

```go
			Pannable:   cameras.Pannable(c.Model),
```

Derived on every read, never stored — an allowlist change takes effect on the
next `/api/wall` fetch without re-running setup.

- [ ] **Step 9: Backfill the model for existing installs**

`settings.json` files written before this change have no `model`, so those
cameras would never pan. In `Discover`, which already holds live `sources`,
backfill silently. Add after the sources are fetched and before returning:

```go
	s.mu.Lock()
	for _, src := range sources {
		model, mac, _ := src.Parts()
		if sel, ok := s.settings.Cameras[mac]; ok && sel.Model == "" && model != "" {
			sel.Model = model
			s.settings.Cameras[mac] = sel
		}
	}
	s.mu.Unlock()
	_ = s.save() // best-effort: a failed backfill costs pannability, not correctness
```

Match the surrounding lock discipline — if `Discover` already holds `s.mu` at
that point, drop the Lock/Unlock rather than double-locking.

- [ ] **Step 10: Run the full test suite**

Run: `./scripts/test.sh`
Expected: `go test ./...` passes, Swift tests pass.

- [ ] **Step 11: Commit**

```bash
git add internal/cameras/pannable.go internal/cameras/pannable_test.go \
        internal/cameras/store.go internal/setup/service.go scripts/test.sh
git commit -m "feat: identify pannable cameras and persist camera model"
```

---

### Task 4: The camerawall PTZ endpoint

**Files:**
- Create: `internal/ptz/limiter.go`
- Create: `internal/ptz/limiter_test.go`
- Modify: `internal/go2rtc/client.go` (add `PTZ`, near `AddStream` ~line 165)
- Modify: `cmd/camerawall/main.go` (route table ~line 98, handler)

**Interfaces:**
- Consumes: `cameras.Pannable`, `setup.Service.WallCameras()`, Task 2's `api/wyze/ptz` endpoint.
- Produces: `POST /api/cameras/{id}/ptz` with body `{"dir":"left|right|up|down"}` → 204 / 400 / 404 / 409 / 501 / 502.

- [ ] **Step 1: Write the failing limiter test**

Create `internal/ptz/limiter_test.go`:

```go
package ptz

import (
	"testing"
	"time"
)

func TestLimiterAllowsFirstCommand(t *testing.T) {
	l := NewLimiter(150 * time.Millisecond)
	if !l.Begin("aa:bb") {
		t.Fatal("first command should be allowed")
	}
}

func TestLimiterDropsWhileInFlight(t *testing.T) {
	l := NewLimiter(150 * time.Millisecond)
	if !l.Begin("aa:bb") {
		t.Fatal("first command should be allowed")
	}
	if l.Begin("aa:bb") {
		t.Error("second command should be dropped while the first is in flight")
	}
}

func TestLimiterDropsInsideInterval(t *testing.T) {
	l := NewLimiter(time.Hour) // long interval: the rate limit, not the in-flight guard
	l.Begin("aa:bb")
	l.End("aa:bb")
	if l.Begin("aa:bb") {
		t.Error("command inside the interval should be dropped")
	}
}

func TestLimiterAllowsAfterInterval(t *testing.T) {
	l := NewLimiter(time.Millisecond)
	l.Begin("aa:bb")
	l.End("aa:bb")
	time.Sleep(5 * time.Millisecond)
	if !l.Begin("aa:bb") {
		t.Error("command after the interval should be allowed")
	}
}

func TestLimiterIsPerCamera(t *testing.T) {
	l := NewLimiter(time.Hour)
	if !l.Begin("aa:bb") {
		t.Fatal("camera A should be allowed")
	}
	if !l.Begin("cc:dd") {
		t.Error("camera B must not be throttled by camera A")
	}
}

// A stuck arrow key must not queue: 20 rapid presses send one command.
func TestLimiterBurstSendsOnce(t *testing.T) {
	l := NewLimiter(time.Hour)
	sent := 0
	for i := 0; i < 20; i++ {
		if l.Begin("aa:bb") {
			sent++
			l.End("aa:bb")
		}
	}
	if sent != 1 {
		t.Errorf("burst of 20 sent %d commands, want 1", sent)
	}
}
```

- [ ] **Step 2: Run it to verify it fails**

Run: `go test ./internal/ptz/ -v`
Expected: FAIL — package does not exist.

- [ ] **Step 3: Implement the limiter**

Create `internal/ptz/limiter.go`:

```go
// Package ptz rate-limits camera movement commands.
//
// macOS key repeat fires 10-15 events/sec while an arrow is held, and every
// PTZ command rides the same TUTK control channel as the video. Commands are
// dropped rather than queued: a queue turns a stuck key into minutes of drift
// on a camera nobody is watching.
package ptz

import (
	"sync"
	"time"
)

type state struct {
	inFlight bool
	last     time.Time
}

type Limiter struct {
	interval time.Duration
	mu       sync.Mutex
	cams     map[string]*state
}

func NewLimiter(interval time.Duration) *Limiter {
	return &Limiter{interval: interval, cams: map[string]*state{}}
}

// Begin reports whether a command for id may be sent now. When it returns
// true the caller MUST call End when the command completes.
func (l *Limiter) Begin(id string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()

	st, ok := l.cams[id]
	if !ok {
		st = &state{}
		l.cams[id] = st
	}
	if st.inFlight {
		return false
	}
	if !st.last.IsZero() && time.Since(st.last) < l.interval {
		return false
	}
	st.inFlight = true
	return true
}

// End releases the in-flight guard and starts the interval clock.
func (l *Limiter) End(id string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if st, ok := l.cams[id]; ok {
		st.inFlight = false
		st.last = time.Now()
	}
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `go test ./internal/ptz/ -v`
Expected: PASS, all six tests.

- [ ] **Step 5: Add the go2rtc client method**

In `internal/go2rtc/client.go`, next to `AddStream`:

```go
// PTZ nudges a camera one step. dir is left|right|up|down.
func (c *Client) PTZ(ctx context.Context, stream, dir string) error {
	q := url.Values{"src": {stream}, "dir": {dir}}
	return c.do(ctx, http.MethodPost, "/api/wyze/ptz?"+q.Encode())
}
```

(If Task 2 Step 9 took the MAC-registry fallback, use `"mac": {mac}` here and
pass the MAC through from the handler instead of the stream name.)

- [ ] **Step 6: Add the route**

In `cmd/camerawall/main.go`, after the `/api/wall` line:

```go
	mux.HandleFunc("POST /api/cameras/{id}/ptz", s.ptz) // consumed by the display app
```

Note it is deliberately **not** wrapped in `s.auth`: the display app does not
hold the setup token, exactly as `GET /api/wall` does not.

- [ ] **Step 7: Add the handler**

In `cmd/camerawall/main.go`, near the other handlers:

```go
// ptzLimiter is process-wide: one appliance, one set of cameras.
var ptzLimiter = ptz.NewLimiter(150 * time.Millisecond)

func (s *server) ptz(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")

	var body struct {
		Dir string `json:"dir"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<10)).Decode(&body); err != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	switch body.Dir {
	case "left", "right", "up", "down":
	default:
		http.Error(w, "bad direction", http.StatusBadRequest)
		return
	}

	var cam *cameras.Camera
	for _, c := range s.svc.WallCameras() {
		if c.ID == id {
			cc := c
			cam = &cc
			break
		}
	}
	if cam == nil {
		http.Error(w, "unknown camera", http.StatusNotFound)
		return
	}
	if !cam.Pannable {
		http.Error(w, "camera does not pan", http.StatusNotImplemented)
		return
	}

	if !ptzLimiter.Begin(id) {
		w.WriteHeader(http.StatusConflict) // dropped, deliberately not queued
		return
	}
	defer ptzLimiter.End(id)

	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()

	if err := s.svc.Client.PTZ(ctx, cam.StreamName, body.Dir); err != nil {
		// Logged and dropped. A failed pan must never disturb the stream.
		log.Printf("ptz %s %s: %v", id, body.Dir, err)
		http.Error(w, "camera command failed", http.StatusBadGateway)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
```

Add `"time"` and the `internal/cameras` and `internal/ptz` imports if absent.

- [ ] **Step 8: Verify it builds and the suite passes**

Run: `go build ./... && ./scripts/test.sh`
Expected: build succeeds, all tests pass.

- [ ] **Step 9: Verify each status code by hand**

With the appliance running (use `ctx_execute` with `fetch`, not curl):

| Request | Expected |
|---|---|
| valid pannable camera, `{"dir":"left"}` | 204, camera moves |
| same again immediately | 409 |
| `{"dir":"sideways"}` | 400 |
| unknown camera id | 404 |
| a fixed (non-pan) camera | 501 |

- [ ] **Step 10: Commit**

```bash
git add internal/ptz cmd/camerawall/main.go internal/go2rtc/client.go
git commit -m "feat: add rate-limited PTZ endpoint to the control plane"
```

---

### Task 5: Arrow-key panning in the wall app

**Files:**
- Modify: `Sources/CameraWallApp/WallModel.swift` (`WallCamera` ~line 9; `WallConfigClient` ~line 45)
- Modify: `Sources/CameraWallApp/main.swift` (`keyDown` line 157, `move(by:)` line 170)

**Interfaces:**
- Consumes: `POST /api/cameras/{id}/ptz` from Task 4; `pannable` from Task 3.
- Produces: no new public surface.

- [ ] **Step 1: Add `pannable` to the camera model**

In `WallModel.swift`, in `WallCamera`, after `cloudDependent`:

```swift
    var pannable: Bool?
```

Optional so a `/wall` response from an older `camerawall` still decodes.

- [ ] **Step 2: Add the fire-and-forget PTZ call**

The client type is `WallConfigClient` (a struct; the view controller holds one
as `private let config = WallConfigClient()`). Its doc comment currently reads
"The wall is a renderer, not a config owner: it never writes." That stays true
of *configuration* but not of the type, so amend it first:

```swift
/// Reads wall configuration from the config service, and sends camera
/// commands to it.
///
/// The wall is a renderer, not a config owner: it never writes configuration.
/// Everything editable lives behind the dashboard, so a crash-looping wall can
/// always be fixed from elsewhere (docs/AMENDMENT-01-setup-dashboard.md).
/// Pan/tilt is a command, not state — it changes where a camera points, never
/// what the appliance believes.
struct WallConfigClient {
```

Then add, alongside `wall()`:

```swift
    /// Nudges a camera. Fire-and-forget by design: the wall is unattended, so
    /// a failed pan is logged and dropped rather than shown. Never blocks the
    /// render loop and never changes what is drawn.
    func ptz(cameraID: String, dir: String) async {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/cameras/\(cameraID)/ptz"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{\"dir\":\"\(dir)\"}".utf8)
        req.timeoutInterval = 3

        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse,
               http.statusCode != 204 && http.statusCode != 409 {
                // 409 is an expected drop (rate limit), not worth logging.
                NSLog("ptz \(cameraID) \(dir): HTTP \(http.statusCode)")
            }
        } catch {
            NSLog("ptz \(cameraID) \(dir): \(error.localizedDescription)")
        }
    }
```

- [ ] **Step 3: Route arrows to panning when fullscreen**

In `main.swift`, replace the `keyDown` body:

```swift
    override func keyDown(with event: NSEvent) {
        let columns = max(gridColumns, 1)

        // In fullscreen the arrows drive the camera, not the selection.
        if fullscreenIndex != nil {
            switch event.keyCode {
            case 123: pan("left")
            case 124: pan("right")
            case 126: pan("up")
            case 125: pan("down")
            case 36, 76: toggleFullscreen()
            case 53: exitFullscreen()
            default: super.keyDown(with: event)
            }
            return
        }

        switch event.keyCode {
        case 123: move(by: -1)                      // ←
        case 124: move(by: 1)                       // →
        case 126: move(by: -columns)                // ↑
        case 125: move(by: columns)                 // ↓
        case 36, 76: toggleFullscreen()             // Return / Enter
        case 53: exitFullscreen()                   // Escape
        default: super.keyDown(with: event)
        }
    }

    private func pan(_ dir: String) {
        guard let index = fullscreenIndex, index < tiles.count else { return }
        let camera = tiles[index].camera
        guard camera.pannable == true else { return }  // fixed cameras: silent no-op

        // Someone is actively adjusting this camera; don't yank it back to the
        // grid mid-pan.
        restartFullscreenTimer()

        Task { await config.ptz(cameraID: camera.id, dir: dir) }
    }
```

Names are confirmed against the current source: `tiles` is
`[CameraTileView]` (`main.swift:15`), `CameraTileView` exposes `camera`
(used as `tiles.map(\.camera)` at `main.swift:86`), and the client instance is
`config` (`main.swift:19`). `fullscreenTimeout` is 30s (`main.swift:29`).

- [ ] **Step 4: Extract the fullscreen timer so a pan can restart it**

`toggleFullscreen` currently builds the timer inline. Pull it out so `pan` can
reuse it:

```swift
    private func restartFullscreenTimer() {
        fullscreenTimer?.invalidate()
        fullscreenTimer = nil
        guard fullscreenTimeout > 0, fullscreenIndex != nil else { return }
        fullscreenTimer = Timer.scheduledTimer(withTimeInterval: fullscreenTimeout,
                                               repeats: false) { [weak self] _ in
            Task { @MainActor in self?.exitFullscreen() }
        }
    }
```

Then replace the inline timer block inside `toggleFullscreen` with a call to
`restartFullscreenTimer()`.

- [ ] **Step 5: Build the app**

Run: `./scripts/build-app.sh`
Expected: builds with no warnings introduced.

- [ ] **Step 6: Commit**

```bash
git add Sources/CameraWallApp/WallModel.swift Sources/CameraWallApp/main.swift
git commit -m "feat: pan and tilt a fullscreened camera with the arrow keys"
```

---

### Task 6: Hardware verification and documentation

The test that decides whether this ships. Everything before this can pass with
a camera that never moves.

**Files:**
- Modify: `README.md` (Features, Limitations)
- Modify: `docs/CAMERAS.md`
- Modify: `THIRD-PARTY-LICENSES.md`

**Interfaces:**
- Consumes: all prior tasks.
- Produces: nothing consumed by other tasks.

- [ ] **Step 1: Verify panning works end to end**

On the real wall with a Pan v3: fullscreen it, press each arrow. The camera
moves in the matching direction. Confirm `left`/`right`/`up`/`down` are not
transposed or inverted — if they are, swap the mapping in `ptzDirs` (Task 2
Step 9), regenerate the patch, rebuild.

- [ ] **Step 2: Verify grid mode is untouched**

In the grid, arrows still move tile focus and never move a camera. Enter
fullscreens, Escape returns.

- [ ] **Step 3: Verify a fixed camera does nothing**

Fullscreen a non-pan camera, press every arrow. Nothing moves, nothing is
drawn, no dialog appears. Check the log shows no repeated errors.

- [ ] **Step 4: Verify the stream survives a burst — the real risk**

Hold an arrow key down for 10 seconds on a streaming Pan v3, release, then:

```bash
~/Library/Application\ Support/CameraWall/bin/rtsp-probe rtsp://127.0.0.1:8554/<camera> 15
```

Expected: the stream never stalls, drops out, or reconnects during or after the
burst; resolution and frame rate match a pre-burst baseline. **If the stream
stalls, stop and report** — the control channel is being starved and the rate
limit or `ctrlMu` needs rework before this ships.

- [ ] **Step 5: Verify the auto-return timer**

Fullscreen a pannable camera, wait until just before `fullscreenTimeout`, press
an arrow. The wall must stay fullscreen and restart the countdown.

- [ ] **Step 6: Update the docs**

- `README.md` Features: add a line — arrows pan and tilt a fullscreened
  pan/tilt camera; fixed cameras ignore them.
- `README.md` Limitations: pan/tilt only on TUTK pan models; no presets, cruise
  points, or motion tracking.
- `README.md` "How it works": note go2rtc is patched, not stock, and link the spec.
- `docs/CAMERAS.md`: record which models were observed to pan.
- `THIRD-PARTY-LICENSES.md`: state that go2rtc is built from v1.9.14 **with
  Camera Wall patches applied** (`patches/`), still MIT.

- [ ] **Step 7: Commit**

```bash
git add README.md docs/CAMERAS.md THIRD-PARTY-LICENSES.md
git commit -m "docs: document pan/tilt controls and the patched go2rtc build"
```

---

## Upstream follow-up (not part of this plan)

`patches/0001-wyze-ptz.patch` is already in `git format-patch` form. Once
hardware-verified, it can go to `AlexxIT/go2rtc` as a PR. If merged, delete the
patch and revert `fetch-go2rtc.sh` to the release-download path — the
camerawall and Swift layers are unaffected.
