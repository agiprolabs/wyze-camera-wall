# Camera inventory — template

Record what your fleet actually is. Transport and site determine how each
camera behaves during an outage, and neither is guessable from the model alone.

> Your real inventory contains camera names and LAN addresses. Keep it in
> `docs/CAMERAS.local.md`, which is gitignored.

## Inventory

| Camera | Nickname | Camera IP | Site | Transport | Streams here? |
|---|---|---|---|---|---|
| `front_door` | Front Door | 192.168.1.20 | local | TUTK | ✅ H.264 1920×1080 @ 20 fps |
| `warehouse` | Warehouse | 10.0.5.11 | remote | TUTK | ❌ different site |

Populate it from the dashboard, or:

```bash
curl -s http://127.0.0.1:5081/api/cameras | jq '.cameras[]
  | {name, site, transport, status, camIp}'
```

## What the columns mean

**Site** — whether the camera shares a LAN with this appliance. Computed by
comparing its IP against the host's networks. Remote cameras belong to another
site's appliance and default to hidden; that is not a fault.

**Transport** — which protocol the bridge speaks to the camera:

| Transport | Models | Media path | Survives an internet outage? |
|---|---|---|---|
| **TUTK** | most of the fleet | direct LAN P2P | **yes**, if the camera is local |
| **Gwell** | Window Cam (`GW_WC`), OG (`GW_GC1`/`GC2`) | direct LAN P2P via `gwell-proxy` | **yes**, if local |
| **WebRTC / KVS** | doorbell lineage (`GW_BE1`, `GW_DBD`) | Wyze cloud signalling every session | **no** |

## Two traps

**Transport does not imply reachability.** TUTK survives an outage only when
the camera is on the same LAN as the bridge. The Wyze cloud reports each
camera's IP *on its own network*, so a remote camera looks ordinary in the API
and then fails with `discovery timeout` — it is trying LAN-direct P2P to an
address that does not exist here. The model tells you which protocol is spoken,
not whether there is a path to speak it over.

**The bridge cannot tell you which cameras work.** It reports
`state: "streaming"` for cameras whose media path does not exist at all. Use it
to explain a dark tile, never to detect one — the wall's own decoded-frame
progress is the only real liveness signal.

## First connect is slow

TUTK P2P discovery routinely exceeds 25 s on a cold start, and go2rtc answers
RTSP **404** while a producer is still being established. So:

- connect timeouts must be **60 s or more**
- **404 means "still connecting"**, not "offline"

Verify a stream directly with:

```bash
.build/bin/rtsp-probe rtsp://127.0.0.1:8554/<camera> 15
```
