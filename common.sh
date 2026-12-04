# Shared paths and the LaunchAgent label. Sourced by install.sh, uninstall.sh, and status.sh.
# shellcheck shell=bash
# Variables below are used by the scripts that source this file.
# shellcheck disable=SC2034

LABEL="io.github.avalidurl.barless"
PREFIX="${HOME}/Library/Application Support/barless"
BIN="${PREFIX}/barless"
AGENT_DIR="${HOME}/Library/LaunchAgents"
PLIST="${AGENT_DIR}/${LABEL}.plist"
LOG="${HOME}/Library/Logs/barless.log"
DOMAIN="gui/$(id -u)"

# Previous project name, still cleaned up on install and uninstall so existing
# touchbar-off users can migrate without leaving two agents running.
LEGACY_LABEL="io.github.avalidurl.touchbar-off"
LEGACY_PREFIX="${HOME}/Library/Application Support/touchbar-off"
LEGACY_BIN="${LEGACY_PREFIX}/touchbar-off"
LEGACY_PLIST="${AGENT_DIR}/${LEGACY_LABEL}.plist"

remove_legacy_touchbar_off() {
  if command -v launchctl >/dev/null 2>&1 && launchctl print "${DOMAIN}/${LEGACY_LABEL}" >/dev/null 2>&1; then
    launchctl bootout "${DOMAIN}/${LEGACY_LABEL}" >/dev/null 2>&1 || true
    echo "Stopped leftover ${LEGACY_LABEL}."
  fi
  if [ -f "$LEGACY_PLIST" ]; then
    rm -f "$LEGACY_PLIST"
    echo "Removed leftover ${LEGACY_PLIST}."
  fi
  if [ -e "$LEGACY_BIN" ]; then
    rm -f "$LEGACY_BIN"
    echo "Removed leftover ${LEGACY_BIN}."
  fi
  rmdir "$LEGACY_PREFIX" 2>/dev/null || true
}
