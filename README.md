# Keymote

Keymote is a macOS menu-bar app that maps Apple Siri Remote (A2854) and Xiaomi MIRC
(VID/PID `2717:32B8`) to keyboard and system actions.

## Features

- Configurable tap and long-press actions for the directional clickpad, Back,
  TV, Play/Pause, Mute, volume, and Siri buttons.
- Interactive Apple and MIRC layouts for selecting and editing buttons.
- Independent mappings per remote model, with app-specific inheritance within
  each model. Existing Apple mappings are migrated without replacing user choices.
- App-specific profiles for Terminal, Ghostty, Otty, Kitty, Chrome, Edge, and
  ChatGPT, plus a default profile. Profiles can inherit an action from the
  default profile.
- Create named profiles with the **+** button beneath the profile list. Choose
  an existing profile to copy its effective mappings for every remote model;
  the copy is independent of future source changes. Optionally link an app for
  automatic switching, or link one later from the profile header. A custom app
  profile takes priority over its built-in profile.
- Delete the selected profile with **−** after confirmation. Default cannot be
  deleted. Deleted profiles stay removed after restarting; deleting a custom
  app profile restores its built-in profile, or Default when none is available.
- Volume buttons switch tabs in supported profiles; long-press continues to
  adjust system volume. The default profile keeps normal system-volume control.
- TV can open a user-selected application. Long-press TV opens the macOS
  application switcher; use Left/Right to select, Centre to confirm, or Back
  to cancel.
- Chinese and English interfaces, light/dark/system appearance options, and a
  Dock visibility setting.
- Optional Siri-button voice transcription using the Mac microphone. Choose
  on-device macOS Speech by default, or configure OpenAI/OpenRouter cloud
  transcription; cloud credentials are encrypted in local configuration.

## Roadmap

See the [Phase 1 completed summary](docs/phase-1-completed.md) for the shipped
feature set and current boundaries.

The [Phase 2 development plan](docs/phase-2-development-plan.md) tracks broader
work including custom shortcut actions with conflict handling and signed
application updates. Named app profiles are now available.

## Run and build

```sh
swift run Keymote
./scripts/build-app.sh
open dist/Keymote.app
```

Keymote requests Input Monitoring permission to receive paired remote HID
events and Accessibility permission to send configured keyboard actions. Pair
the remote in System Settings before opening Keymote.

### Capture touchpad HID data

Run `swift run Keymote --diagnose-touchpad`, then open **Diagnostics**, perform
each touchpad gesture, and copy the trace. This mode exclusively opens the
remote's matching HID interfaces and records the digitizer (usage page `0x0D`)
interface's raw input reports, including their report ID and bytes. It does not
inject configured actions. The trace is for mapping a physical remote before
adding a gesture handler or event suppression rule.

`build-app.sh` prefers the first local Apple Development identity so macOS
privacy grants stay stable across local rebuilds. Set
`KEYMOTE_SIGNING_IDENTITY` to choose one explicitly. The legacy
`SRI_VIBE_SIGNING_IDENTITY` name remains supported for existing local setups.

To launch automatically after logging in to macOS, move `dist/Keymote.app` to
Applications, open it there, and enable **Device → Application → Launch at login**.
The switch reflects the macOS login-item registration rather than a saved app
preference. If approval is required, use **Open Login Items…** to allow Keymote
in System Settings. Turning the switch off unregisters the login item.

## Diagnose remote input

For safe hardware calibration, run:

```sh
open dist/Keymote.app --args --diagnose-input
```

Diagnostic mode logs recognized button presses and never sends actions to
another app.

### Xiaomi MIRC setup

Select the connected MIRC in **Device**, then open **Mappings**. Its schematic
layout includes direction/OK, Back, Home, Menu, volume, voice, power and TV keys.
All thirteen buttons have built-in assignments verified on physical hardware
(firmware 2671). To recalibrate, choose a button and click **Learn key**, then
briefly press and release the physical button within 15 seconds.
Learned assignments override built-in codes and persist across restarts
and are shared by MIRC devices of this model. Relearning a code replaces its
previous button assignment. Buttons without Bluetooth keyboard reports cannot
be learned; vendor audio reports are recorded only in diagnostic mode.

Direction/OK/Back and volume taps have navigation/system-volume defaults; the
voice key uses existing Mac-microphone transcription when enabled. Other keys,
double taps and holds start with no action. MIRC profiles inherit tap mappings
from the MIRC Default profile. Apple profiles and mappings remain separate.
Voice input does not capture the MIRC's built-in microphone.

Button timing defaults to a 400 ms hold threshold and a 200 ms double-tap
window. Buttons with no resolved double-tap action fire a single tap immediately
on release; mapped double taps wait for the second press. Gesture deadlines are
checked every 16 ms, including during UI tracking. Existing 600/300 ms defaults
upgrade once; other custom timing values are preserved.

Only the selected remote is opened for input. Where macOS denies exclusive
access to the MIRC keyboard interface, Keymote reads raw reports and temporarily
suppresses native keyboard output on that specific device service using
[Apple's UserKeyMapping API](https://developer.apple.com/library/archive/technotes/tn2450/).
Other keyboards are unaffected. Previous service mappings are restored on device
switch, disconnect or normal exit. If Keymote is forcibly terminated, reopen it
to restore the saved mapping, or disconnect the remote. Changes subsequently
made by another app are preserved. If device isolation cannot be established,
Keymote reports the error and does not execute MIRC mappings.

`--diagnose-input` now records selected-device HID values and raw reports,
including unrecognized MIRC codes, while sending no configured actions. Raw
capture is bounded; use **Reconnect** to start another capture. Use short presses
first to identify the keys, then verify double taps, holds and reconnect behavior.

Verified MIRC report 1 keyboard usages (page `0x07`), captured 2026-10-15:

| Button | Usage | Button | Usage |
| --- | --- | --- | --- |
| Up | `0x52` | Down | `0x51` |
| Left | `0x50` | Right | `0x4F` |
| OK | `0x28` | Back | `0xF1` |
| Home | `0x4A` | Menu | `0x65` |
| Volume + | `0x80` | Volume − | `0x81` |
| Voice | `0x3E` | Power | `0x66` |
| TV | `0x35` | | |

Reports contain three 16-bit little-endian array entries; the captured device
places the code in the second entry. An all-zero keyboard payload releases all
keys. Vendor reports 6–8 are excluded from button decoding.

The MIRC TV key is configurable in both the interactive layout and form list.
It starts with no action; non-default profiles inherit its tap assignment from
the MIRC Default profile. Existing configurations receive missing TV gesture
bindings without changing any saved assignments.
