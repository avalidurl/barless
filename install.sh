#!/bin/bash
# Build, install, and start barless for the current user. No sudo required.
set -euo pipefail

cd "$(CDPATH='' cd -- "$(dirname "$0")" && pwd)"
# shellcheck source=common.sh
source ./common.sh

if [ "${1:-}" = "--status" ]; then
  exec ./status.sh
fi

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

clang -framework Foundation -framework IOKit -O2 -o barless barless.m

mkdir -p "$PREFIX" "$AGENT_DIR" "$(dirname "$LOG")"
cp -f barless "$BIN"
chmod 755 "$BIN"

# Replace a previously loaded agent so install is idempotent.
if launchctl print "${DOMAIN}/${LABEL}" >/dev/null 2>&1; then
  launchctl bootout "${DOMAIN}/${LABEL}" >/dev/null 2>&1 || true
fi

# Stop and remove a leftover touchbar-off agent so both do not run at once.
remove_legacy_touchbar_off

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
