#!/bin/bash
# Build, install, and start barless for the current user. No sudo required.
set -euo pipefail

cd "$(CDPATH='' cd -- "$(dirname "$0")" && pwd)"
# shellcheck source=common.sh
source ./common.sh

MIGRATE=0
INTERVAL=""
while [ $# -gt 0 ]; do
  case "$1" in
    --status) exec ./status.sh ;;
    --migrate) MIGRATE=1 ;;
    --interval)
      shift
      INTERVAL="${1:-}"
      case "$INTERVAL" in ''|*[!0-9.]*) echo "--interval needs a number of seconds (0 disables the safety timer)." >&2; exit 2 ;; esac
      ;;
    -h|--help)
      cat <<USAGE
usage: ./install.sh [--migrate] [--interval SECONDS]
  --migrate           also stop and remove the older personal agent ${PERSONAL_LABEL}
  --interval SECONDS  safety-timer period written to the LaunchAgent (default 2, 0 disables)
  --status            print status and exit
USAGE
      exit 0
      ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
  shift
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "barless only runs on macOS." >&2
  exit 1
fi

if [ "$(id -u)" -eq 0 ]; then
  echo "Do not run as root. This installs for your user only and does not need sudo." >&2
  exit 1
fi

if ! command -v clang >/dev/null 2>&1; then
  echo "clang not found. Install the Xcode command line tools:" >&2
  echo "  xcode-select --install" >&2
  exit 1
fi

clang "${BARLESS_FRAMEWORKS[@]}" -O2 -Wall -o barless barless.m

mkdir -p "$PREFIX" "$AGENT_DIR" "$(dirname "$LOG")"
cp -f barless "$BIN"
chmod 755 "$BIN"

# Replace a previously loaded agent so install is idempotent.
if launchctl print "${DOMAIN}/${LABEL}" >/dev/null 2>&1; then
  launchctl bootout "${DOMAIN}/${LABEL}" >/dev/null 2>&1 || true
fi

# Stop and remove a leftover touchbar-off agent so both do not run at once.
remove_legacy_touchbar_off

# The older personal agent is only replaced on request.
if should_migrate_personal "$MIGRATE"; then
  migrate_personal_agent
fi

ENV_BLOCK=""
if [ -n "$INTERVAL" ]; then
  ENV_BLOCK="  <key>EnvironmentVariables</key>
  <dict>
    <key>BARLESS_INTERVAL</key>
    <string>${INTERVAL}</string>
  </dict>"
fi

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${BIN}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ProcessType</key>
  <string>Background</string>
  <key>LowPriorityIO</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>5</integer>
${ENV_BLOCK}
</dict>
</plist>
PLIST

launchctl bootstrap "$DOMAIN" "$PLIST"

# If the strip is still drawn after the backlight is off, hide the Now Playing Touch UI.
launchctl disable "${DOMAIN}/com.apple.nowplayingtouchui" >/dev/null 2>&1 || true
killall NowPlayingTouchUI >/dev/null 2>&1 || true

echo "Installed ${LABEL}."
echo "Binary:  ${BIN}"
echo "Agent:   ${PLIST}"
echo "Log:     ${LOG}"
echo
./status.sh
