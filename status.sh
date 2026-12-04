#!/bin/bash
# Print LaunchAgent state and the Touch Bar (DFR) backlight power state.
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
  if [ -n "${pid:-}" ]; then
    echo "PID: ${pid}"
  fi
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

# The IODisplayParameters "brightness" value often stays at a small non-zero
# number (18 on the tested M1 MacBook Pro) even when the backlight is off.
# "off" is CurrentPowerState == 0, or BrightnessMilliNits == 0 if power is missing.
power="$(printf '%s\n' "$dfr" | sed -n 's/.*"CurrentPowerState"=\([0-9][0-9]*\).*/\1/p' | head -n 1)"
millinits="$(printf '%s\n' "$dfr" | sed -n 's/.*"BrightnessMilliNits"={[^}]*"value"=\([0-9][0-9]*\).*/\1/p' | head -n 1)"
brightness="$(printf '%s\n' "$dfr" | sed -n 's/.*"brightness"={[^}]*"value"=\([0-9][0-9]*\).*/\1/p' | head -n 1)"
raw="$(printf '%s\n' "$dfr" | sed -n 's/.*"rawBrightness"={[^}]*"value"=\([0-9][0-9]*\).*/\1/p' | head -n 1)"

echo "DFR power state:    ${power:-unknown} (off when this is 0)"
echo "DFR milli-nits:     ${millinits:-unknown} (off when this is 0)"
echo "DFR brightness:     ${brightness:-unknown} (informational; this may stay non-zero when the bar is off)"
echo "DFR rawBrightness:  ${raw:-unknown} (informational; this may stay at 15 even when the bar is off)"

off=0
if [ "${power:-}" = "0" ]; then
  off=1
elif [ -z "${power:-}" ] && [ "${millinits:-}" = "0" ]; then
  off=1
fi

if [ "$off" = "1" ]; then
  echo "Backlight looks off."
else
  echo "Backlight does not look off. If the strip is still drawn, try:"
  echo "  launchctl disable ${DOMAIN}/com.apple.nowplayingtouchui"
  echo "  killall NowPlayingTouchUI"
fi
