#!/bin/bash
# Stop barless, remove the LaunchAgent and binary, and re-enable Now Playing Touch UI.
set -euo pipefail

cd "$(CDPATH='' cd -- "$(dirname "$0")" && pwd)"
# shellcheck source=common.sh
source ./common.sh

MIGRATE=0
for arg in "$@"; do
  case "$arg" in
    --migrate) MIGRATE=1 ;;
    -h|--help)
      echo "usage: ./uninstall.sh [--migrate]"
      echo "  --migrate  also stop and remove the older personal agent ${PERSONAL_LABEL}"
      exit 0
      ;;
    *) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
  esac
done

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

# The older personal agent is only removed on request.
if should_migrate_personal "$MIGRATE"; then
  migrate_personal_agent
fi

# Restore the Now Playing Touch UI that install.sh disables.
if command -v launchctl >/dev/null 2>&1; then
  launchctl enable "${DOMAIN}/com.apple.nowplayingtouchui" >/dev/null 2>&1 || true
fi

echo "Uninstalled ${LABEL}."
echo "The Touch Bar backlight may come back once macOS redraws the Control Strip."
echo "The log at ${LOG} was left in place."
