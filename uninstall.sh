#!/bin/bash
# Stop barless, remove the LaunchAgent and binary, and re-enable Now Playing Touch UI.
set -euo pipefail

cd "$(CDPATH='' cd -- "$(dirname "$0")" && pwd)"
# shellcheck source=common.sh
source ./common.sh

if [ "$(id -u)" -eq 0 ]; then
  echo "Do not run as root. Uninstall from your own user account, without sudo." >&2
  exit 1
fi

if command -v launchctl >/dev/null 2>&1 && launchctl print "${DOMAIN}/${LABEL}" >/dev/null 2>&1; then
  launchctl bootout "${DOMAIN}/${LABEL}" >/dev/null 2>&1 || true
fi

rm -f "$PLIST"
rm -f "$BIN"
rmdir "$PREFIX" 2>/dev/null || true

# Also remove a leftover touchbar-off agent from the previous project name.
remove_legacy_touchbar_off

# Restore the Now Playing Touch UI that install.sh disables.
if command -v launchctl >/dev/null 2>&1; then
  launchctl enable "${DOMAIN}/com.apple.nowplayingtouchui" >/dev/null 2>&1 || true
fi

echo "Uninstalled ${LABEL}."
echo "The Touch Bar backlight may come back once macOS redraws the Control Strip."
echo "The log at ${LOG} was left in place."
