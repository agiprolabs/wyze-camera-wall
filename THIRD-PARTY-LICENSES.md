# Third-party components

A Camera Wall release bundles software from other projects. This file records
what, under which licence, and how to obtain its source.

## docker-wyze-bridge — AGPL-3.0

```text
Project:  https://github.com/IDisposable/docker-wyze-bridge
Licence:  GNU Affero General Public License v3.0
Binaries: wyze-bridge, gwell-proxy
```

**This is the licence that constrains redistribution.** The AGPL requires that
anyone receiving these binaries can obtain the corresponding source.

Releases satisfy this by building from a **pinned, unmodified upstream tag**
and recording it in `build-provenance.json`:

```json
{ "bridge": { "repo": "…", "tag": "v4.5.0", "commit": "da56b95…" } }
```

Anyone can reproduce the binaries byte-for-byte intent with:

```bash
./scripts/build-helpers.sh
```

We apply **no patches**. If that ever changes, the modifications must be
published under AGPL-3.0 as well.

### Why this does not make Camera Wall AGPL

Camera Wall talks to the bridge over RTSP and HTTP as a **separate process**.
It does not link against it, embed it, or derive from its source. That is
ordinary aggregation of independent programs, so the Camera Wall code stays
MIT.

Shipping the two together in one archive is distribution of an aggregate: the
AGPL obligations attach to the bridge binaries, not to our code.

**If you would rather not distribute AGPL binaries at all**, ship only the
Camera Wall components and let `scripts/build-helpers.sh` fetch and build the
bridge on the target machine. Then you distribute nothing of theirs. That is
the `--no-helpers` release mode.

*This is a description of the approach taken, not legal advice. If you plan to
distribute commercially, take your own.*

## go2rtc — MIT

```text
Project:  https://github.com/AlexxIT/go2rtc
Licence:  MIT
Binaries: go2rtc
Also:     www/video-rtc.js, embedded in the bridge's own web UI
```

MIT permits redistribution with the copyright notice retained.

## FFmpeg — LGPL-2.1+ / GPL-2+ depending on build

Only bundled if you place a binary in `.build/helpers/ffmpeg`. Releases do
**not** ship one by default — installs use Homebrew's, or go without.

FFmpeg's licence depends on the flags it was compiled with. If you bundle one,
determine its licence and comply with it; a build configured with `--enable-gpl`
or `--enable-nonfree` carries obligations an LGPL build does not.

Camera Wall does not link FFmpeg. The bridge invokes it as a subprocess for
JPEG snapshots and for Gwell/OG cameras.

## Camera Wall — MIT

Everything under `Sources/`, `cmd/`, `internal/`, `web/`, `scripts/` and
`docs/` is MIT. See [LICENSE](LICENSE).

## Not affiliated with Wyze

Wyze is a trademark of Wyze Labs, Inc. This project is not affiliated with,
endorsed by, or supported by them, and uses no Wyze source code.
