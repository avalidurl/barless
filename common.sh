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

# A hand-rolled personal agent from before this project existed. It is only ever
# touched when the user passes --migrate (or answers yes at the prompt), because
# it may be the thing that is currently keeping their Touch Bar dark.
PERSONAL_LABEL="com.gokhanturhan.touchbar-off"
PERSONAL_PLIST="${AGENT_DIR}/${PERSONAL_LABEL}.plist"

# Compile flags shared by build.sh, install.sh, and the Makefile.
BARLESS_FRAMEWORKS=(-framework Foundation -framework AppKit -framework IOKit)

personal_agent_present() {
  [ -f "$PERSONAL_PLIST" ] || { command -v launchctl >/dev/null 2>&1 && launchctl print "${DOMAIN}/${PERSONAL_LABEL}" >/dev/null 2>&1; }
}

# Stop and remove com.gokhanturhan.touchbar-off. Only call this after an explicit opt-in.
migrate_personal_agent() {
  if command -v launchctl >/dev/null 2>&1 && launchctl print "${DOMAIN}/${PERSONAL_LABEL}" >/dev/null 2>&1; then
    launchctl bootout "${DOMAIN}/${PERSONAL_LABEL}" >/dev/null 2>&1 || true
    echo "Stopped ${PERSONAL_LABEL}."
  fi
  if [ -f "$PERSONAL_PLIST" ]; then
    rm -f "$PERSONAL_PLIST"
    echo "Removed ${PERSONAL_PLIST}."
  fi
  # Its binary lives in the same folder the old public touchbar-off used.
  if [ -e "$LEGACY_BIN" ]; then
    rm -f "$LEGACY_BIN"
    echo "Removed ${LEGACY_BIN}."
  fi
  rmdir "$LEGACY_PREFIX" 2>/dev/null || true
}

# Decide whether to migrate the personal agent: --migrate means yes; otherwise ask
# when a person is at the terminal, and leave it alone when there is none.
# Usage: should_migrate_personal "$MIGRATE_FLAG"   (flag is 1 or 0)
should_migrate_personal() {
  personal_agent_present || return 1
  [ "${1:-0}" = "1" ] && return 0
  if [ -t 0 ] && [ -t 1 ]; then
    printf 'Found an older agent, %s. Stop and remove it so only barless runs? [y/N] ' "$PERSONAL_LABEL"
    local answer=""
    read -r answer || true
    case "$answer" in y|Y|yes|YES) return 0 ;; esac
  else
    echo "Note: ${PERSONAL_LABEL} is still installed. Re-run with --migrate to replace it." >&2
  fi
  return 1
}

remove_legacy_touchbar_off() {
  if command -v launchctl >/dev/null 2>&1 && launchctl print "${DOMAIN}/${LEGACY_LABEL}" >/dev/null 2>&1; then
    launchctl bootout "${DOMAIN}/${LEGACY_LABEL}" >/dev/null 2>&1 || true
    echo "Stopped leftover ${LEGACY_LABEL}."
  fi
  if [ -f "$LEGACY_PLIST" ]; then
    rm -f "$LEGACY_PLIST"
    echo "Removed leftover ${LEGACY_PLIST}."
  fi
  # The personal agent runs the very same path, so leave the binary alone while its
  # plist exists; migrate_personal_agent removes it when the user opts in.
  if [ -e "$LEGACY_BIN" ] && ! personal_agent_present; then
    rm -f "$LEGACY_BIN"
    echo "Removed leftover ${LEGACY_BIN}."
  fi
  rmdir "$LEGACY_PREFIX" 2>/dev/null || true
}
