# Gotchas

Things that cost real debugging time building this. Each one presented as
something other than what it was.

## 1. RTSP interleaved channels are assigned by the server, not requested

A client does not choose its interleaved channels. go2rtc allocates them by
track index and returns the assignment in the SETUP response:

```text
C: Transport: RTP/AVP/TCP;unicast;interleaved=0-1     <- what we asked for
S: Transport: RTP/AVP/TCP;unicast;interleaved=2-3     <- what we got
```

Wyze streams carry **audio as track 0**, so video arrives on channel 2. A client
that assumes channel 0 reads the audio channel, decodes nothing, and reports a
perfectly healthy session — RTSP connects, PLAY succeeds, the state machine says
"streaming", and the tile stays black forever.

Always parse `interleaved=` from the SETUP response and filter on that channel.

## 2. A simpler fixture hides the bug

`scripts/dev-testcam.sh` generates **video-only** streams, so video lands on
channel 0 and the bug above is invisible. It only appeared against a real
camera.

The fixture is still worth having — it makes the app buildable with no Wyze
account — but it belongs *alongside* real-camera testing, never instead of it.

## 3. Nothing upstream can tell you a stream is frozen

Liveness comes only from the wall's own decoded-frame progress.

This was verified the hard way: the previous architecture reported
`state: "streaming"` for four cameras, two of which were at a different physical
site with no reachable media path, failing with `discovery timeout` at that
same moment. A status field tracks a session, not whether bytes arrive.

Stall detection (no frame progress for 10s ⇒ rebuild the session) is the only
real signal.

## 4. First connect takes longer than feels reasonable

Wyze P2P discovery routinely exceeds 25 seconds on a cold start, and go2rtc
answers RTSP **404** while a producer is still being established — which reads
as "stream does not exist" rather than "not connected yet".

So:

- connect timeouts must be **60s or more**
- **404 means "still connecting"**, not "offline"

Treating 404 as fatal makes every cold boot look like a dead camera.

## 5. go2rtc's `/api/config` serves credentials in plaintext

`GET /api/config` returns the configuration verbatim, including the Wyze
password and API key stored in its `wyze:` block. Binding its API anywhere but
`127.0.0.1` publishes those to the whole network, unauthenticated.

The loopback binding in the generated config is a security control, not a
default.

## 6. Keychain: existence checks must not decrypt

Looking up attributes never prompts. Adding `-w` decrypts, and decryption is
what triggers the authorization dialog.

Anything on a polling path must check existence only. A status endpoint that
decrypted five secrets every four seconds produced an unclosable stream of
system dialogs — each authorization immediately followed by the next poll
asking again. It reads as a password being rejected.

Also: **never `-U` an existing item.** `add-generic-password -U -A` against an
item that already exists is an access-control *change*, and macOS gates that
behind its own dialog every time. Delete, then create.

Verified empirically:

| operation | prompts? |
|---|---|
| create new item with `-A` | no |
| read item with `-A` | no |
| delete item | no |
| `-U -A` on existing item | **yes** |

## 7. Tiles must be 16:9, letterboxed

Deriving cell size by dividing the window by rows and columns produces tiles
whose aspect follows the window, not the video. Two cameras on a 16:9 screen
became two 8:9 tiles — taller than wide — and `resizeAspectFill` then cropped
away most of every frame.

Size tiles to 16:9, centre the grid, and let the leftover space become shared
letterbox bars.

## 8. `pkill -f` misses these processes

Both `camerawall` and `go2rtc` run with their working directory set, so they
appear in the process table as `./camerawall`. A path-based pattern silently
misses them, and the next start then fails to bind its port — which reads as
misconfiguration rather than a stale process.

Match executable names: `pkill -x camerawall`.

## 9. Wyze renegotiates resolution mid-stream

A camera opened at 640×360 and switched to 1920×1080 seconds later. The format
description cannot be built once from SDP `sprop-parameter-sets` and kept.

Honour in-band SPS/PPS and rebuild the format description when a parameter set
actually changes — but *only* then. Most cameras repeat SPS/PPS on every
keyframe, and rebuilding each time churns the decoder.

## 10. Camera nicknames are arbitrary user text

They come from the Wyze app and end up inside RTSP URLs. Expect spaces,
punctuation, emoji, and stray leading whitespace — one camera in the test fleet
is literally `" Valley Register"`.

Reduce them to something safe and stable before use.

## 11. Transport does not imply reachability

TUTK cameras stream over direct LAN P2P and survive an internet outage — but
only when the camera shares a LAN with the appliance.

The Wyze cloud reports each camera's IP **on its own network**, so a camera at
another site looks completely ordinary in the API and then fails with
`discovery timeout`, because it is attempting LAN-direct P2P to an address that
does not exist locally.

The model tells you which protocol is spoken. It does not tell you there is a
path to speak it over.

## 12. SwiftPM may not build at all

Some Xcode Command Line Tools installs ship a `libPackageDescription.dylib` that
exports no symbols, so every `Package.swift` fails to link with an undefined
symbol error that looks like a manifest problem.

This project builds with `swiftc` directly for that reason — which has the
happy side effect that no full Xcode install is required.

A related one: the same CLT installs can ship a stale duplicate `SwiftBridging`
module map (`module.modulemap` alongside `bridging.modulemap`), breaking every
`import AppKit`. Removing the older file fixes it.
