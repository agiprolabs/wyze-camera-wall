# Building

## Requirements

```text
Apple Silicon Mac        arm64 only; a Rosetta build is refused
macOS 14+
Xcode Command Line Tools xcode-select --install
Go 1.24+                 brew install go       (streaming helpers)
Node 20+                 brew install node     (dashboard)
ffmpeg                   brew install ffmpeg   (optional — see below)
```

**Full Xcode is not required.** The build uses `swiftc` directly rather than
SwiftPM, which keeps provisioning a headless appliance simple.

`Package.swift` is present for contributors who prefer an IDE, but is not the
supported build path. On some Command Line Tools installs SwiftPM cannot build
at all — the shipped `libPackageDescription.dylib` exports no symbols, so every
manifest fails to link. `scripts/build-app.sh` sidesteps that entirely.

## Build

```bash
./scripts/build-helpers.sh   # wyze-bridge, gwell-proxy, go2rtc (native arm64)
./scripts/build-app.sh       # CameraWall.app + rtsp-probe
./scripts/test.sh            # unit tests
```

`build-helpers.sh` is a mechanical translation of upstream's Dockerfile: it
clones `IDisposable/docker-wyze-bridge` at a pinned tag, reads `GO2RTC_VERSION`
**out of that Dockerfile** rather than hardcoding it, fetches the matching
macOS go2rtc binary, builds both Go binaries `CGO_ENABLED=0 GOOS=darwin
GOARCH=arm64`, verifies every output with `lipo`, and records provenance.

Version skew between the bridge and go2rtc is the likeliest silent breakage,
which is why the version is parsed rather than pinned in two places.

## ffmpeg

Needed only for JPEG snapshots and for Gwell/OG cameras, whose sidecar spawns
one ffmpeg per camera. A TUTK-only fleet with no snapshots does not need it.

For an appliance, prefer a vendored static arm64 build in
`Contents/Helpers/` over Homebrew: a `brew upgrade` should not be able to
change the video path, and `/opt/homebrew` may not be on the appliance user's
`PATH`.

## Signing

Builds are ad-hoc signed, which is fine for a machine you build on. For
distribution, sign each helper and the bundle with a Developer ID, enable the
hardened runtime, then notarize and staple.

Do **not** sandbox the app: the bridge needs arbitrary outbound UDP to the LAN
and inbound P2P return traffic.

An appliance that trips a Gatekeeper prompt after an OS update has failed its
unattended requirement, so whichever path you choose, record it — it changes
the update procedure.

## Running an unsupported configuration

Upstream publishes `linux/amd64` and `linux/arm64` images only. `darwin/arm64`
is not a configuration they build, test, or support. Nothing in the code
prevents it and it has worked unpatched so far, but we own it:

1. Pin the bridge to a tag, never track `main`.
2. Read `GO2RTC_VERSION` from the Dockerfile at build time.
3. Treat an upstream bump as a platform change: rebuild, re-verify
   architecture, and re-test streams before deploying.
4. Keep the previous known-good helper set for rollback.

Report anything upstream only after reproducing it on Linux.
