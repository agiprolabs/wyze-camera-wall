# Amendment 01 — local web dashboard for setup and administration

> **Update:** the `camera-wall-api` described here shipped as `camerawall`,
> and docker-wyze-bridge was later removed entirely — go2rtc gained native Wyze
> support. The reasoning for a separate control-plane process still holds.


**Amends:** PRD V4 §4.1 (credentials), §10 (app responsibilities), §11 (repo layout)
**Status:** accepted
**Date:** 2026-08-24

## Change

Add a **local React dashboard** for setup and administration, served by a new
native Go helper. Users enter Wyze credentials and manage cameras in a browser
rather than through a shell script.

V4 §4.1 specified `scripts/set-credentials.sh` — a terminal prompt writing to
the Keychain. That script stays as the headless path, but it is not a
reasonable primary experience for an appliance.

## Why this is the right shape

The obvious objection is that V4 spent considerable effort removing a browser
from this project. This does not reintroduce it, because **the two browsers
solve different problems**:

| | V4's rejected browser | This dashboard |
|---|---|---|
| Runs | 24/7 on the TV | occasionally, on a phone or laptop |
| Renders | eight live H.264 streams | forms and status text |
| On the critical path | yes — every frame | no — the wall runs without it |
| Cost | GBs of RAM, WebRTC negotiation, kiosk workarounds | a few MB, only while open |

The display path stays exactly as V4 specifies: native Swift, RTSP,
VideoToolbox, zero-copy. **No video ever flows through the dashboard.** Web is
the right tool for a settings form and the wrong tool for a camera wall; V4
rejected the latter, not the former.

It also removes a genuine appliance problem. Setup previously required a
keyboard attached to the TV — which V4 §1 explicitly does not want. Now the
Mac mini can be headless during provisioning and configured from a phone.

## Architecture

```text
CameraWall.app        Swift · display only · grid, VideoToolbox, fullscreen
camerawall-config     Go · HTTP · serves the React dashboard + config API
                           Keychain credentials · cameras.json · bridge proxy
wyze-bridge → go2rtc  Go · streaming
```

This revives V3 §10's `camera-wall-api` as a **native Go binary instead of a
container**, and takes config ownership back out of the Swift app (reversing
V4 §0 row 8).

### Why Go rather than folding it into the Swift app

1. **Runs headless.** Setup happens before the TV is connected, and before the
   display app can usefully run.
2. **Survives display failure.** If the wall is crash-looping on a bad config,
   the thing that fixes config must not be inside it.
3. **Same toolchain as the bridge**, already proven to build native arm64.
4. **Not blocked** on the Swift toolchain.

The Swift app becomes strictly a renderer, which is a cleaner seam than V4 had.

## Security requirements

The dashboard accepts the most sensitive values in the system, so:

1. **Bind `127.0.0.1` by default.** LAN binding is opt-in (`--listen`), because
   binding to the LAN puts a credential form on an unauthenticated local port.
2. **When LAN-bound, require a setup token** — printed to the console and the
   log on start, supplied as a query param or header. Not a login system;
   enough that a random device on the network cannot post credentials.
3. **Secrets are write-only.** The API never returns a stored credential. Reads
   return presence only: `{"WYZE_EMAIL": {"set": true}}`. Never a masked value
   either — masks leak length and prefix.
4. **Straight to Keychain.** Credentials are never written to disk, never
   logged, and never echoed back in a response body.
5. **No secrets in URLs** — POST bodies only, so nothing lands in logs or
   history.
6. **Unchanged from V4 §19:** no port is forwarded at the router. The dashboard
   is LAN-only, like everything else.

## API contract

```text
GET  /api/status                 bridge health + camera count + credential presence
GET  /api/credentials            presence only, never values
POST /api/credentials            {WYZE_EMAIL, WYZE_PASSWORD, WYZE_API_ID,
                                  WYZE_API_KEY, WYZE_TOTP_KEY?} → Keychain
POST /api/credentials/verify     attempt a Wyze login, report success/failure
DELETE /api/credentials          clear all

GET  /api/cameras                normalized Camera[] — config joined to bridge state
PUT  /api/cameras/:id            rename · reorder · enable · aspect · audio
POST /api/cameras/:id/reconnect
POST /api/system/restart-streams

GET  /api/health                 config service's own health
```

`Camera` remains exactly the V3 §10 interface. The abstraction boundary is
unchanged — no Wyze-specific field crosses it.

## Repo layout delta

```text
cmd/camerawall-config/       Go service
web/                         React + TypeScript + Vite dashboard
  src/
  dist/                      built assets, go:embed'd into the binary
```

Embedding the built dashboard into the Go binary keeps the shipped artifact a
single file, consistent with every other helper.

## Plan impact

Adds **Phase 2b — setup dashboard**, which runs *before* Phase 2 rather than
after: it is how credentials get entered in the first place. It needs no Swift,
so it proceeds while the toolchain issue is resolved.

`scripts/set-credentials.sh` is retained for headless provisioning and CI.
