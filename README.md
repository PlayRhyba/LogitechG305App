# G305 for macOS

A small, unofficial replacement for Logitech G Hub for the **Logitech G305 Lightspeed** wireless mouse on macOS. It is written in Swift and talks to the mouse in user space over **HID++ 2.0**, Logitech's vendor protocol. No kernel extension or DriverKit driver is involved.

The project has three parts:

- **G305Kit** is a Swift library that implements HID++ over Apple's CoreHID framework.
- **G305** is a menu-bar app for everyday use.
- **`g305ctl`** is a command-line tool for scripting and debugging.

> Not affiliated with or endorsed by Logitech. Use at your own risk. Writing the onboard profile changes the mouse's memory, so back it up first (see [Safety](#safety)).

## How it works

The G305 already works as a standard mouse on macOS. G Hub changes its settings by sending HID++ commands through the vendor-defined interface of the Lightspeed receiver (usage page `0xFF00`). This project opens that interface with CoreHID and sends the same commands.

Settings are kept in one of two places:

| Where | What | Works without the app? |
|---|---|---|
| **On the mouse** (onboard profile, feature `0x8100`) | DPI levels, default DPI level, DPI shift, report rate, and what each of the 6 buttons does | Yes, on any computer |
| **On the Mac** (event tap) | Keyboard shortcuts, typed text, delays, and per-app actions for buttons 3 and up | Only while the app is running |

Before a profile is written to the mouse, it is rebuilt with a valid CRC-16/CCITT checksum. After writing, every sector is read back and compared with what was sent.

### Onboard mode vs. host mode

The mouse has two modes:

- In **onboard mode** (the default), it runs the profile stored in its memory.
- In **host mode**, live DPI and report-rate commands take effect, but nothing is saved on the mouse.

The menu-bar app stays in onboard mode and changes settings by rewriting the stored profile. `g305ctl` can switch between the two modes.

## Features

### Menu-bar app

- Shows the connection state, the mouse's name and its battery level. It follows the receiver and the mouse as they connect, sleep and reconnect.
- Lets you pick the active DPI level, the same as pressing the DPI button. The mouse remembers the level when it is switched off.
- Edits the profile stored on the mouse: DPI levels, the default level, report rate and button assignments. You review the changes, then save them to the mouse or revert them.
- Edits Mac button actions. A rule assigns a button to a sequence of keyboard shortcuts, typed text and delays, either for all apps or for one app. Presets include Back (⌘[), Forward (⌘]), Mission Control and App Windows.
- Can launch at login.

Tip: to give the DPI button a Mac action, set it to "Button 6" in the onboard profile, then add a rule for button 6.

### `g305ctl`

```
usage: g305ctl [-v] [--device N] <command> [<command> ...]

  probe               name, protocol, features, DPI, report rate, battery, mode
  status              mode, DPI, report rate, battery
  mode host|onboard   switch mode (onboard reloads the stored profile)
  dpi N               set the live DPI
  rate HZ             set the live report rate (host mode only on the G305)
  watch               follow the receiver and mouse connecting and disconnecting
  profile show
  profile set [dpi=400,800,1600,3200] [default=N] [shift=N] [rate=HZ]
              [buttonN=ACTION ...] [--dry-run]
  profile level N        switch to DPI level N, like pressing the DPI button
  profile restore FILE   write the user sectors from a backups/*.json file
```

You can chain commands, for example `g305ctl mode host dpi 800 status`. The values for `buttonN=ACTION` are:

- `left`, `right`, `middle`, `back`, `forward` and `button1`–`button16`
- `dpi-cycle`, `dpi-up`, `dpi-down`, `dpi-default` and `dpi-shift`
- `disabled`

Only `profile set` and `profile restore` write to the mouse's onboard memory.

## Requirements

- macOS 15 or later, because CoreHID requires it. Development targets macOS 27.
- Swift 6 toolchain (Xcode 16 or later).
- A G305 paired with its Lightspeed receiver. Other HID++ 2.0 mice may partly work but haven't been tested.
- Python 3 with `hidapi`, only if you want to use the prototype tools.

## Building and running

```sh
# Command-line tool
swift build -c release --product g305ctl
.build/release/g305ctl probe

# Menu-bar app, bundled and signed at build/G305.app
scripts/build-app.sh
open build/G305.app

# Tests
swift test
```

`build-app.sh` signs the app with your Apple Development certificate if it finds one, or with the identity in `$SIGN_IDENTITY`. Without either, it signs ad-hoc. A stable signature keeps the Accessibility permission across rebuilds. With an ad-hoc signature, macOS asks for the permission again after each build.

### Permissions

- **Accessibility** is needed for Mac button actions, because the app uses an active `CGEventTap`. Turn it on for G305 under System Settings › Privacy & Security › Accessibility.
- **Input Monitoring** is needed only if opening the receiver fails with a permissions error. Grant it to the app, or to your terminal when using `g305ctl`.

## Project layout

```
Package.swift            SwiftPM package: G305Kit, g305ctl, G305Menu, tests
Sources/G305Kit/         HID++ library
  HIDPPMessage.swift       message encoding, decoding and error codes
  HIDPPChannel.swift       request/response matching and notifications
  Receiver.swift           finds and opens the receiver through CoreHID
  G305.swift               feature lookup, name, DPI, report rate, battery, mode
  OnboardProfile.swift     onboard profile format, parsing and CRC
  ProfileDraft.swift       editable profile with validation
  G305+Profiles.swift      reading and writing profile memory
  MouseMonitor.swift       connect, disconnect and DPI-level events
  ButtonRules.swift        model for Mac-side button actions
Sources/G305Menu/        SwiftUI menu-bar app and event tap
Sources/g305ctl/         command-line tool
Tests/G305KitTests/      unit tests (Swift Testing)
scripts/build-app.sh     builds and signs build/G305.app
tools/                   Python prototypes (hidapi): probe, live settings, backup
backups/                 JSON backups of the onboard profile memory
```

## Safety

- Back up the onboard memory before you write anything:

  ```sh
  python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
  .venv/bin/python tools/backup_profiles.py
  ```

  The script reads every user sector and ROM sector twice, checks their CRCs and saves them to `backups/`. It writes nothing to the mouse.
- Use `g305ctl profile set … --dry-run` to see what would be written without writing it.
- Use `g305ctl profile restore backups/<file>.json` to write a backup back to the mouse.

## Acknowledgements

The protocol details come from the public HID++ work in [libratbag](https://github.com/libratbag/libratbag) and Piper, [Solaar](https://github.com/pwr-Solaar/Solaar), and the `hidpp` tools.
