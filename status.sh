#!/bin/bash
# Print LaunchAgent state and the Touch Bar (DFR) backlight brightness.
set -euo pipefail

cd "$(CDPATH='' cd -- "$(dirname "$0")" && pwd)"
# shellcheck source=common.sh
source ./common.sh

echo "Agent: ${LABEL}"

if command -v launchctl >/dev/null 2>&1 && launchctl print "${DOMAIN}/${LABEL}" >/dev/null 2>&1; then
  # launchctl print is verbose; pull the useful lines.
  info="$(launchctl print "${DOMAIN}/${LABEL}" 2>/dev/null || true)"
  state="$(printf '%s\n' "$info" | awk '/^[[:space:]]*state = / { print $3; exit }')"
  pid="$(printf '%s\n' "$info" | awk '/^[[:space:]]*pid = / { print $3; exit }')"
  echo "State: running (launchctl state=${state:-unknown}${pid:+, pid ${pid}})"
else
  if [ -f "$PLIST" ]; then
    echo "State: loaded plist present but agent is not running"
    echo "Plist: ${PLIST}"
  else
    echo "State: not installed"
  fi
fi

if [ -x "$BIN" ]; then
  echo "Binary: ${BIN}"
fi

if command -v launchctl >/dev/null 2>&1 && launchctl print "${DOMAIN}/${LEGACY_LABEL}" >/dev/null 2>&1; then
  echo "Leftover: ${LEGACY_LABEL} is still loaded. Run ./install.sh to migrate, or ./uninstall.sh to remove it."
elif [ -f "$LEGACY_PLIST" ] || [ -e "$LEGACY_BIN" ]; then
  echo "Leftover: files from ${LEGACY_LABEL} are still present. Run ./install.sh to migrate, or ./uninstall.sh to remove them."
fi

if personal_agent_present; then
  echo "Older agent: ${PERSONAL_LABEL} is still installed. Run ./install.sh --migrate to replace it."
fi

if [ "$(uname -s)" != "Darwin" ]; then
  echo "DFR backlight: (ioreg only available on macOS)"
  exit 0
fi

dfr="$(ioreg -r -n backlight-dfr -l -w 0 2>/dev/null || true)"
if [ -z "$dfr" ]; then
  echo "DFR backlight: no backlight-dfr device found."
  echo "This helper's backlight watcher uses AppleARMBacklight, which is present on"
  echo "Apple Silicon Touch Bar Macs. Intel Macs are untested."
  exit 0
fi

brightness="$(printf '%s\n' "$dfr" | sed -n 's/.*"brightness"={[^}]*"value"=\([0-9][0-9]*\).*/\1/p' | head -n 1)"
raw="$(printf '%s\n' "$dfr" | sed -n 's/.*"rawBrightness"={[^}]*"value"=\([0-9][0-9]*\).*/\1/p' | head -n 1)"
power="$(printf '%s\n' "$dfr" | sed -n 's/.*"CurrentPowerState"=\([0-9][0-9]*\).*/\1/p' | head -n 1)"

echo "DFR brightness:     ${brightness:-unknown} (off when this is 0)"
echo "DFR rawBrightness:  ${raw:-unknown} (this may stay at 15 even when the bar is off)"
echo "DFR power state:    ${power:-unknown} (off when this is 0)"

if [ "${brightness:-}" = "0" ]; then
  echo "Backlight looks off."
else
  echo "Backlight does not look off. If the strip is still drawn, try:"
  echo "  launchctl disable ${DOMAIN}/com.apple.nowplayingtouchui"
  echo "  killall NowPlayingTouchUI"
fi
