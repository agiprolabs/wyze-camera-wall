# Third-party components

A Camera Wall release bundles software from other projects. This file records
what, under which licence, and how to obtain its source.

## Previously: docker-wyze-bridge (AGPL-3.0) — no longer used

Earlier versions bundled [docker-wyze-bridge](https://github.com/IDisposable/docker-wyze-bridge),
which is AGPL-3.0. It has been removed: go2rtc v1.9.14 added a native
`wyze://` source that speaks Wyze's P2P protocol directly, so the bridge was a
layer that, for TUTK cameras, did nothing go2rtc could not do itself.

**Camera Wall now ships no AGPL code.** The whole distribution is MIT.

That project is still the better choice for camera families go2rtc does not
cover — OG/Gwell models and doorbell-lineage hardware — and remains excellent
work by its maintainers.

## go2rtc — MIT

```text
Project:  https://github.com/AlexxIT/go2rtc
Licence:  MIT
Binaries: go2rtc
Also:     www/video-rtc.js, embedded in the bridge's own web UI
```

MIT permits redistribution with the copyright notice retained.

## FFmpeg — not bundled

Releases ship no FFmpeg binary and Camera Wall does not require one. Nothing in
the streaming path invokes it.

## Camera Wall — MIT

Everything under `Sources/`, `cmd/`, `internal/`, `web/`, `scripts/` and
`docs/` is MIT. See [LICENSE](LICENSE).

## Not affiliated with Wyze

Wyze is a trademark of Wyze Labs, Inc. This project is not affiliated with,
endorsed by, or supported by them, and uses no Wyze source code.
