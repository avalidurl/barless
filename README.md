# barless

Turn the MacBook Touch Bar backlight fully off and keep it off, without sudo and without turning off System Integrity Protection.

macOS has no setting for this. If the bar flickers, ghosts, shows burn-in, or is cracked or failing, the usual advice is to kill `TouchBarServer`, tweak NVRAM, or pay for an app that only hides the drawn UI. Those leave the backlight on, or they need privileges you should not have to give up. This helper uses Apple's own private brightness client to switch that backlight off and hold it there.

## Why the usual fixes fall short

- `killall TouchBarServer` only helps for a moment. macOS starts it again, and the bar comes back.
- Restarting `TouchBarServer` or running "fix the Touch Bar" scripts often needs `sudo`. That is more privilege than this job requires, and it is easy to leave the bar in a worse state.
- Disabling `TouchBarServer` itself is blocked by System Integrity Protection. Turning SIP off for this is a poor trade.
- Paid "hide the Touch Bar" apps typically cover or fade the content. The backlight can stay on, so flicker, glow, and burn-in do not go away.

## What this does

`barless` is a small user-level program plus a `KeepAlive` LaunchAgent that starts at login.

It loads the private `DFRBrightness.framework`, talks to `DFRBrightnessClient`, and calls `turnOff`, `dimToStep:0`, and `setBrightness:0`. Every 50 ms it does that again, watches the `backlight-dfr` `AppleARMBacklight` power state through IOKit, and if the bar wakes it kills `ControlStrip`, which is often what redrew it.

It does not need `sudo`. It does not change SIP. It does not restart `TouchBarServer`. Uninstalling it returns the usual login setup, including the Now Playing Touch UI.

## Install

You need a Mac with a Touch Bar and the Xcode command line tools (`xcode-select --install`) so `clang` is available.

```bash
git clone https://github.com/avalidurl/barless.git
cd barless
./install.sh
```

That compiles the helper, copies it to `~/Library/Application Support/barless`, writes a LaunchAgent named `io.github.avalidurl.barless` with the correct path under your home directory, and bootstraps it. It also disables and stops `NowPlayingTouchUI`, which can leave a visible strip even after the backlight is off.

You can also run `make` to compile only, or `./build.sh`, which does the same compile.

If you previously installed this project under the name `touchbar-off`, `./install.sh` stops and removes that leftover agent so the two do not run at once.

## Uninstall

```bash
./uninstall.sh
```

This boots the agent out, removes the LaunchAgent plist and the installed binary, and re-enables `com.apple.nowplayingtouchui`. It also removes a leftover `io.github.avalidurl.touchbar-off` agent if one is still present. The log at `~/Library/Logs/barless.log` is left in place. The Touch Bar backlight may come back once macOS redraws the Control Strip.

## How to verify

```bash
./status.sh
```

`./install.sh --status` prints the same report.

You want the agent running, and the DFR backlight `brightness` at `0`. `rawBrightness` may stay at `15` even when the bar is off; that is normal. `CurrentPowerState` should be `0`.

To check the same values yourself:

```bash
ioreg -r -n backlight-dfr -l -w 0 | grep -E 'brightness|rawBrightness|CurrentPowerState'
```

If brightness is `0` but the strip is still drawn:

```bash
launchctl disable gui/$(id -u)/com.apple.nowplayingtouchui
killall NowPlayingTouchUI
```

A log is appended to `~/Library/Logs/barless.log`. When the bar stays dark you will see an `ok dark` heartbeat about once a minute. A `reassert` line means the helper had to force it off again.

## How it works

The interesting part is not a public API. The helper `dlopen`s `/System/Library/PrivateFrameworks/DFRBrightness.framework/DFRBrightness` and uses `DFRBrightnessClient`. The IOKit side looks up `AppleARMBacklight` services whose parent is `backlight-dfr`, then reads `IOPowerManagement` / `CurrentPowerState`. That watcher is the Apple Silicon path.

The LaunchAgent is an ordinary per-user job: `RunAtLoad` plus `KeepAlive`, no root, no system domain.

## Tested on

- 13-inch MacBook Pro (M1, 2020), model identifier `MacBookPro17,1`
- macOS 27.2.1 (build 26B131)

Intel Touch Bar Macs have the same problem, but this tree has not been tested there. The brightness client may still work; the wake watcher that looks for `AppleARMBacklight` likely will not.

## Caveats

- This uses a private Apple framework. A macOS update can change or remove it, and the helper may stop working until it is updated.
- The 50 ms loop has a small, ongoing CPU cost. In return, the backlight is reasserted quickly when something tries to wake the bar.
- Function keys, Control Strip buttons, and other Touch Bar UI are not visible while the backlight is off. The physical keys still work according to your keyboard settings; you just cannot see the strip.
- Do not run this with `sudo`. Do not restart `TouchBarServer` to "make it take effect."

## FAQ

**The function keys no longer appear on the Touch Bar.** That is expected. The bar is powered down, so nothing is drawn on it. Use the physical keys, or uninstall if you need the strip back.

**Is this the same as an app that hides the Touch Bar?** No. Those usually hide or cover the UI. This turns the backlight off.

**Will this work after I log out and back in?** Yes. The LaunchAgent starts at login and is kept alive if it exits.

**Do I need to disable SIP?** No.

**Can I see whether it is still running?** Run `./status.sh`, or `launchctl print gui/$(id -u)/io.github.avalidurl.barless`.

## License

MIT. See [LICENSE](LICENSE).

This project is not affiliated with, endorsed by, or sponsored by Apple Inc. Touch Bar and MacBook are trademarks of Apple Inc.
