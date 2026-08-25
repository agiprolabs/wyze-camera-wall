#!/usr/bin/env bash
#
# install.sh — turn this Mac into a camera-wall appliance.
#
# Installs the binaries, registers three LaunchAgents, and configures macOS so
# the wall comes back on its own after a crash, a reboot, or a power cut.
#
# Everything lands in the user's home directory, so no sudo is needed except
# for the power settings — and those are optional and clearly prompted.
#
#   ./scripts/install.sh              install and start
#   ./scripts/install.sh --uninstall  remove agents and installed files
#   ./scripts/install.sh --no-power   skip the sudo power-settings step

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="$HOME/Library/Application Support/CameraWall"
APPDIR="$HOME/Applications"
APP="$APPDIR/CameraWall.app"
AGENTS="$HOME/Library/LaunchAgents"
LOGS="$HOME/Library/Logs/CameraWall"
LISTEN="${CAMERAWALL_LISTEN:-127.0.0.1:5081}"

LABELS=(com.camerawall.service com.camerawall.app)

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m warn:\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m fail:\033[0m %s\n' "$*" >&2; exit 1; }

unload_agents() {
  for label in "${LABELS[@]}"; do
    launchctl bootout "gui/$UID/$label" 2>/dev/null || true
  done
}

# --- uninstall ---------------------------------------------------------------

if [[ "${1:-}" == "--uninstall" ]]; then
  log "stopping agents"
  unload_agents
  rm -f "$AGENTS"/com.camerawall.*.plist
  rm -rf "$APP" "$PREFIX/bin"
  log "removed agents, app and binaries"
  echo "    kept: $PREFIX (state, cameras.json) and your Keychain credentials"
  echo "    to remove those too:"
  echo "      rm -rf \"$PREFIX\""
  echo "      security delete-generic-password -s CameraWall -a WYZE_EMAIL   # etc."
  exit 0
fi

SKIP_POWER=0
[[ "${1:-}" == "--no-power" ]] && SKIP_POWER=1

# --- preflight ---------------------------------------------------------------

[[ "$(uname -m)" == "arm64" ]] || die "Apple Silicon required (got $(uname -m))"

[[ -d "$ROOT/.build/CameraWall.app" ]] || die "CameraWall.app not built — run scripts/build-app.sh"
[[ -x "$ROOT/.build/bin/camerawall" ]] || die "camerawall not built — run scripts/build-app.sh"
[[ -x "$ROOT/.build/bin/go2rtc" ]] || die "go2rtc missing — run scripts/fetch-go2rtc.sh"

mkdir -p "$PREFIX/bin" "$PREFIX/state" "$APPDIR" "$AGENTS" "$LOGS"

# --- stop anything already running ------------------------------------------

log "stopping any running instance"
unload_agents
pkill -f 'CameraWall.app/Contents/MacOS/CameraWall' 2>/dev/null || true
# Match executable names, not path fragments: these are started with cwd set,
# so a path-based pattern silently misses them and the new agent then fails to
# bind its port — which reads as misconfiguration rather than a stale process.
pkill -x camerawall 2>/dev/null || true
pkill -x go2rtc 2>/dev/null || true

# Wait for the ports to actually clear. A process takes a moment to die, and
# bootstrapping an agent into an occupied port fails with "address already in
# use" — which looks like a configuration error rather than a race.
for port in 5081 8554 1984; do
  for _ in $(seq 1 20); do
    lsof -nP -iTCP:$port -sTCP:LISTEN >/dev/null 2>&1 || break
    sleep 0.5
  done
  if lsof -nP -iTCP:$port -sTCP:LISTEN >/dev/null 2>&1; then
    warn "port $port still in use; the agent will retry once it frees up"
  fi
done

# --- install files -----------------------------------------------------------

log "installing binaries to $PREFIX/bin"
cp "$ROOT/.build/bin/camerawall" "$PREFIX/bin/"
cp "$ROOT/.build/bin/go2rtc" "$PREFIX/bin/"
[[ -f "$ROOT/.build/bin/display-tool" ]] && cp "$ROOT/.build/bin/display-tool" "$PREFIX/bin/"
[[ -f "$ROOT/.build/bin/rtsp-probe" ]] && cp "$ROOT/.build/bin/rtsp-probe" "$PREFIX/bin/"

log "installing CameraWall.app to $APPDIR"
rm -rf "$APP"
cp -R "$ROOT/.build/CameraWall.app" "$APP"

# --- launch agents -----------------------------------------------------------

log "installing LaunchAgents"
for label in "${LABELS[@]}"; do
  sed -e "s|__PREFIX__|$PREFIX|g" \
      -e "s|__APP__|$APP|g" \
      -e "s|__LOGS__|$LOGS|g" \
      -e "s|__LISTEN__|$LISTEN|g" \
      "$ROOT/launchd/$label.plist" > "$AGENTS/$label.plist"
done

for label in "${LABELS[@]}"; do
  launchctl bootstrap "gui/$UID" "$AGENTS/$label.plist" 2>/dev/null \
    || warn "could not load $label (already loaded?)"
done

# --- macOS appliance settings ------------------------------------------------

if [[ $SKIP_POWER -eq 0 ]]; then
  log "configuring power and sleep (needs sudo)"
  echo "    disabling sleep, enabling restart after power failure"
  if sudo -v 2>/dev/null; then
    sudo pmset -a sleep 0 displaysleep 0 disksleep 0 2>/dev/null || warn "pmset sleep failed"
    sudo pmset -a autorestart 1 2>/dev/null || warn "pmset autorestart failed"
    sudo pmset -a womp 1 2>/dev/null || true
  else
    warn "sudo declined — power settings unchanged"
  fi
else
  log "skipping power settings (--no-power)"
fi

# Screen saver would cover the wall.
defaults -currentHost write com.apple.screensaver idleTime 0 2>/dev/null || true

# --- report ------------------------------------------------------------------

echo
log "installed"
printf '    app        %s\n' "$APP"
printf '    binaries   %s/bin\n' "$PREFIX"
printf '    logs       %s\n' "$LOGS"
printf '    dashboard  http://%s\n' "$LISTEN"
echo

sleep 3
echo "  agent status:"
for label in "${LABELS[@]}"; do
  status="$(launchctl list | awk -v l="$label" '$3 == l {print $1" (exit "$2")"}')"
  printf '    %-26s %s\n' "$label" "${status:-not running}"
done

echo
if [[ -z "$(security find-generic-password -s CameraWall -a WYZE_EMAIL 2>/dev/null)" ]]; then
  warn "no Wyze credentials yet — the bridge will retry until you add them"
  echo "         open http://$LISTEN"
fi

# Auto-login cannot be scripted safely: it requires an admin authentication and
# is mutually exclusive with FileVault. Report the state and let the operator
# decide, rather than silently weakening disk encryption.
echo
log "remaining manual steps"
if fdesetup status 2>/dev/null | grep -q "FileVault is On"; then
  cat <<'MSG'
    FileVault is ON, so automatic login is unavailable. After a power cut this
    Mac will sit at the login screen until someone types a password.

    For an unattended appliance:
      System Settings > Privacy & Security > FileVault > Turn Off
      System Settings > Users & Groups > Automatic login > <this user>

    That is a real tradeoff. It is defensible for a dedicated non-admin
    appliance account holding no personal data — credentials stay encrypted in
    the Keychain either way — but it is your call to make deliberately.
MSG
else
  cat <<'MSG'
    FileVault is OFF. Enable automatic login so the wall returns unattended:
      System Settings > Users & Groups > Automatic login > <this user>

    Confirm power-on after a power cut:
      System Settings > Energy > Start up automatically after a power failure
MSG
fi

echo
echo "  Verify the whole chain by pulling the plug. It is the only test that counts."
