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

It loads the private `DFRBrightness.framework`, talks to `DFRBrightnessClient`, and calls `turnOff`, `dimToStep:0`, and `setBrightness:0` (the last only where this macOS version has it). It does that once at start, and then only when something says the bar may have lit up. It does not poll in a tight loop. See [How it works](#how-it-works).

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

Options:

- `./install.sh --interval SECONDS` sets the safety-timer period in the LaunchAgent (default `2`, `0` turns the timer off and leaves only events).
- `./install.sh --migrate` also stops and removes an older hand-made agent called `com.gokhanturhan.touchbar-off`, together with its binary. Without the flag, an interactive run asks first, and a non-interactive run leaves it alone and prints a note. See [Migrating from an older agent](#migrating-from-an-older-agent).

If you previously installed this project under the name `touchbar-off` (label `io.github.avalidurl.touchbar-off`), `./install.sh` stops and removes that leftover agent so the two do not run at once.

## Uninstall

```bash
./uninstall.sh
```

This boots the agent out, removes the LaunchAgent plist and the installed binary, and re-enables `com.apple.nowplayingtouchui`. It also removes a leftover `io.github.avalidurl.touchbar-off` agent if one is still present, and with `./uninstall.sh --migrate` the older `com.gokhanturhan.touchbar-off` agent too. The log at `~/Library/Logs/barless.log` is left in place. The Touch Bar backlight may come back once macOS redraws the Control Strip.

## How to verify

```bash
./status.sh
```

`./install.sh --status` prints the same report.

You want the agent running, and the DFR backlight `CurrentPowerState` at `0`. `BrightnessMilliNits` should also be `0`. The IODisplayParameters `brightness` value may stay at a small non-zero number (18 on the tested M1 MacBook Pro) even when the bar is off; that is normal, and `rawBrightness` may stay at `15`.

To check the same values yourself:

```bash
ioreg -r -n backlight-dfr -l -w 0 | grep -E 'CurrentPowerState|BrightnessMilliNits|brightness|rawBrightness'
```

If the power state is `0` but the strip is still drawn:

```bash
launchctl disable gui/$(id -u)/com.apple.nowplayingtouchui
killall NowPlayingTouchUI
```

A log is appended to `~/Library/Logs/barless.log`. It records state changes only: startup, which events were registered, and each time the bar was found lit and turned off again (for example `system wake: re-applying off` or `display state change: bar lit (power=1 state=2), turning off`, followed by `dark after 1 try`). While the bar stays dark nothing is written. Run the binary by hand with `--foreground --verbose` to see every event.

## How it works

barless is event-driven. After it turns the bar off it sleeps, and the process wakes up only for one of these:

| Source | Why |
| --- | --- |
| `DFRBrightnessClient` display-state callback | The bar itself reports a state change. |
| IOKit interest notifications (`kIOGeneralInterest`, `kIOBusyInterest`) on the `AppleARMBacklight` service under `backlight-dfr` | The backlight's power state or properties changed. A matching notification re-attaches if that service is ever recreated. |
| `IORegisterForSystemPower`, `NSWorkspace` wake, screens-did-wake and session-active, and the `screenIsUnlocked` notification | Re-apply after sleep, wake, login, fast user switching, and unlock. |
| A kqueue exit watch on `ControlStrip`, which is re-attached after each restart | `ControlStrip` often redraws the bar; its relaunch triggers a re-check. |
| A coalesced safety timer, every 2 s by default, with 50% leeway | Catches anything the events miss. `--interval 0` or `BARLESS_INTERVAL=0` turns it off. |

When one of these fires, barless reads the display state and the backlight power state. If the bar is lit, it turns it off, checks again 100 ms later, and retries up to five times (about 500 ms in all). Only if the bar is still lit after the third try does it kill `ControlStrip`, and never more than once every 10 seconds. After turning the bar off, the backlight's IOKit power state takes about 0.7 s to fall to `0`, so barless ignores that lag and checks again about 1.7 s later instead of treating it as a failure. Wake, unlock, session-active and `ControlStrip` events re-apply "off" even if the bar already reads dark.

The IOKit side looks up `AppleARMBacklight` services whose parent is `backlight-dfr` and reads `IOPowerManagement` / `CurrentPowerState`. That is the Apple Silicon path.

The LaunchAgent is an ordinary per-user job: `RunAtLoad` plus `KeepAlive`, `ProcessType` `Background` and `LowPriorityIO`, no root, no system domain.

### Resource use

Measured on a 13-inch M1 MacBook Pro (macOS 27.2.1) over 40 s windows, using `proc_pid_rusage` and no `sudo`:

| Version | CPU | Interrupt wakeups/s | Footprint |
| --- | --- | --- | --- |
| barless 0.1, 50 ms loop | 1.43% | 18.5 | 2.8 MB |
| barless 0.2, default 2 s safety timer | 0.014% | 0.5 | 3.6 MB |
| barless 0.2, `--interval 0` (events only) | 0.000% | 0.03 | 3.5 MB |

The 0.5 wakeups per second in the default setup are the safety timer. With the timer off, an idle barless is essentially asleep. Your numbers will differ with your Mac and what else is running.

### Self-test

`./barless --selftest` (after `make`) starts the daemon in the foreground, wakes the bar from a second `DFRBrightnessClient`, and checks that the event path turns it off again, then exits with `0` on pass, `1` on fail and `2` if it could not light the bar to begin with. The bar may flicker for a moment. It does not install anything.

### Migrating from an older agent

If you earlier ran a hand-made agent labelled `com.gokhanturhan.touchbar-off` (binary at `~/Library/Application Support/touchbar-off/touchbar-off`), run `./install.sh --migrate`. It stops that agent, deletes its plist and binary, and starts barless. Without `--migrate`, install and uninstall never touch it.

## Tested on

- 13-inch MacBook Pro (M1, 2020), model identifier `MacBookPro17,1`
- macOS 27.2.1 (build 26B131)

Intel Touch Bar Macs have the same problem, but this tree has not been tested there. The brightness client may still work; the backlight watcher that looks for `AppleARMBacklight` likely will not, and the other events and the safety timer would carry it.

## Caveats

- This uses a private Apple framework. A macOS update can change or remove it, and the helper may stop working until it is updated.
- This relies on macOS telling barless when the bar changes. If a macOS update stops sending those notifications, the safety timer (2 s by default) is the fallback, so the bar could stay lit for up to that long.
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
