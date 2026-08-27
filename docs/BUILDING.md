# Building

## Requirements

```text
Apple Silicon Mac        arm64 only; a Rosetta build is refused
macOS 14+
Xcode Command Line Tools xcode-select --install
Go 1.25+                 brew install go       (control plane)
Node 20+                 brew install node     (dashboard)
(no ffmpeg needed)
```

**Full Xcode is not required.** The build uses `swiftc` directly rather than
SwiftPM, which keeps provisioning a headless appliance simple.

`Package.swift` is present for contributors who prefer an IDE, but is not the
supported build path. On some Command Line Tools installs SwiftPM cannot build
at all — the shipped `libPackageDescription.dylib` exports no symbols, so every
manifest fails to link. `scripts/build-app.sh` sidesteps that entirely.

## Build

```bash
./scripts/build-app.sh   # fetches go2rtc, builds everything
./scripts/install.sh     # install and start
./scripts/test.sh        # unit tests
./scripts/package.sh     # optional: release archive
```

`build-app.sh` fetches go2rtc, builds the control plane, display tool, RTSP
probe and app, verifies the assembled `CameraWall.app` binary is arm64
(and refuses a Rosetta build), and assembles the bundle. `fetch-go2rtc.sh`
pins the version rather than tracking latest and separately verifies the
go2rtc binary it builds is arm64: an upstream release should not change
streaming behaviour on an appliance without someone deciding to, and a stray
`GOARCH` in the environment should not silently ship an x86_64 binary.

### go2rtc is built from source

go2rtc is built from the pinned `v1.9.14` source tag rather than downloaded as
a release binary, with any patches in `patches/` applied before compiling.
This lets Camera Wall carry its own patches (starting with pan/tilt support
over the live TUTK session) instead of depending on upstream shipping them.
Building requires Go 1.25+; the first build downloads go2rtc's full module
graph and can take several minutes — subsequent builds are fast.
`go2rtc-provenance.json` records the source tag and the SHA-256 of each
applied patch.

## Release archive

`./scripts/package.sh` produces `dist/CameraWall-<version>-arm64.tar.gz`.

Useful for deploying to machines you control. For public distribution prefer
having people build from source: an unsigned binary from the internet trips
Gatekeeper, and notarization needs a paid Developer ID.

## Signing

Builds are ad-hoc signed, which is fine for a machine you build on. For
distribution, sign each helper and the bundle with a Developer ID, enable the
hardened runtime, then notarize and staple.

Do **not** sandbox the app: the bridge needs arbitrary outbound UDP to the LAN
and inbound P2P return traffic.

An appliance that trips a Gatekeeper prompt after an OS update has failed its
unattended requirement, so whichever path you choose, record it — it changes
the update procedure.

## Upstream dependency

go2rtc is MIT-licensed and builds cleanly from source on macOS arm64, so this
is a supported configuration — unlike earlier versions of this project, which
ran docker-wyze-bridge outside its container.

Treat a go2rtc version bump as a platform change: rebuild, re-verify
architecture, re-apply and re-verify `patches/`, and re-test streams before
deploying. `fetch-go2rtc.sh` records the source tag and the SHA-256 of each
applied patch in `go2rtc-provenance.json`.
