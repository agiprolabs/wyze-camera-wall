# Camera fleet

Observed at Gate 3/4 bring-up, 2026-08-24. Build host `192.168.40.11` (M4 Mac mini).

## Inventory

All four are **Wyze Pan V3** (`HL_PAN3`), all on the **TUTK** transport, all
`hd` subtype with audio enabled and DTLS on.

| Camera | Nickname | Camera IP | Site | Streams here? |
|---|---|---|---|---|
| `midtown_register` | Midtown Register | 192.168.40.12 | **local** | ✅ H.264 1920×1080 @ 20 fps |
| `midtown_kitchen` | Midtown Kitchen | 192.168.40.36 | **local** | ✅ H.264 1920×1080 @ 15 fps |
| `valley_register` | Valley Register | 192.168.0.28 | **remote** | ❌ discovery timeout |
| `valley_rear` | Valley Rear | 192.168.0.35 | **remote** | ❌ discovery timeout |

Audio is `pcm_s16be` on every camera, exactly as PRD V4 §6.3 anticipated — it
needs separate handling from the H.264 path and cannot be muxed to MP4 under
`-c copy`.

## The two-site problem

`valley_*` cameras are at a **different physical location**. Their addresses are
on `192.168.0.0/24`; this machine is on `192.168.40.0/24` behind gateway
`192.168.40.1`, and neither valley IP answers a ping.

What happens: the bridge asks the Wyze cloud for each camera, and the cloud
returns the IP the camera holds **on its own LAN**. The bridge then builds a
`wyze://192.168.0.35?...` producer and go2rtc attempts LAN-direct P2P to an
address that does not exist on this network. After ~35 s it gives up:

```text
[rtsp] error="streams: wyze: connect failed: discovery timeout" stream=valley_rear
```

This is not a credential, firmware, or bridge problem. All four cameras
authenticate and are discovered normally.

**The bridge cannot tell you which ones actually work.** All four report
`state: "streaming"` on `/api/cameras`, including the two whose RTSP producers
are failing with `discovery timeout` at that same moment. That state tracks the
Wyze *cloud* session, not whether bytes can reach us — so it is unusable as a
liveness signal, and the wall must derive liveness from its own decoded-frame
progress instead (PRD V4 §9.2). The bridge's view is still useful for
*explaining* a dark tile, just not for detecting one.

### Correction to PRD V4 §5

V4 says TUTK cameras are LAN-direct and therefore survive an internet outage.
That is true **only for cameras on the same LAN as the bridge**. Transport
family alone does not determine reachability — location does:

| | Same LAN as bridge | Different site |
|---|---|---|
| **TUTK** | direct UDP P2P, survives an outage | LAN-direct fails; needs relay or a routable path |

The camera model tells you which protocol is spoken. It does not tell you
whether there is a path to speak it over.

## First-connect latency

TUTK P2P discovery is **slow on first connect** — the initial `ffprobe` attempts
timed out at 25 s and returned RTSP 404 even for the local cameras, which reads
as "stream does not exist" rather than "not connected yet". They succeeded on a
retry with a 60 s budget.

Consequences for the app:

- The RTSP client's initial connect timeout must be **≥ 60 s**, well beyond
  anything that feels reasonable for a local socket.
- **RTSP 404 must not be treated as fatal.** It is the normal response while a
  producer is still being established, and the tile should stay in
  *connecting* rather than falling to *offline*.
- The poster-frame path (PRD V4 §6.4) matters more than expected: there is a
  real multi-second window on a cold start with nothing to show.

## Open decision — the valley site

Options, roughly in order of preference:

1. **Site-to-site VPN** (WireGuard / Tailscale) so `192.168.0.0/24` is routable
   from the appliance. LAN-direct P2P then works unchanged, and the wall shows
   all four cameras. Media crosses the WAN, so valley tiles stop surviving an
   internet outage regardless of transport.
2. **A second appliance at valley.** Each site gets its own wall and its own
   local, outage-proof cameras. No cross-site media. Two TVs.
3. **Force cloud-relayed P2P.** Upstream documents relay as a fallback for
   remote TUTK cameras, but the relay machinery in this Go rewrite appears to
   live in the Gwell path, and no env var exposes relay mode for TUTK.
   Would need investigation upstream; not currently working.
4. **Scope V1 to midtown only** and revisit valley later.

Until this is decided, treat the wall as a **two-camera** system for Gates 4–8.
