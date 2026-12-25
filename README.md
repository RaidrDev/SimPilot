# SimPilot

A side window for the iOS Simulator: QA toggles, screenshots, app sandbox tools, deep links,
push notifications and disk cleanup. A small, open source alternative to RocketSim, built on
`xcrun simctl`. No Xcode plugin, no Electron, no network.

<img src="docs/panel.png" width="280" alt="The SimPilot side window: toolbar, simulator, app card and quick actions">

## How it looks

When Simulator is in front, SimPilot docks a narrow window beside it, on whichever side has
room. The menu bar item has the everyday ones: screenshots, launching the app, its data folder
and User Defaults, saved deep links and pushes, and light or dark. There you can also turn the
side window off or open it on its own, for instance to boot a simulator. Everything else is in
the side window.

## What it does

- **Simulator and app:** pick an iOS simulator, boot it or shut it down, and pick one of its
  user-installed apps.
- **Captures:** screenshot to the clipboard or PNG; a clean status bar (9:41, full battery and
  signal) and back.
- **Quick actions:** relaunch in another language; launch, terminate or uninstall the app; open
  its data folder; reset the simulator's keychain.
- **User Defaults editor:** a separate window to search and delete keys.
- **Deep links and push:** saved per app, run with one click.
- **Display:** light or dark, and Dynamic Type at Standard, Large or the largest accessibility size.
- **Disk:** see what each simulator takes up and delete the unavailable or shut down ones.

Destructive actions (shutting down, uninstalling, deleting a key or a simulator, resetting the
keychain) ask first. In English and Spanish. Requires macOS 14 or later and Xcode with
an iOS Simulator runtime.

Following the Simulator window needs no permission. Telling several booted simulators apart
does: allow SimPilot in **System Settings → Privacy & Security → Accessibility**, which it uses
only to read Simulator's window title, position and minimized state. A build signed ad hoc (the
default here) loses that permission every time you rebuild. Without it, and with several
simulators booted, shutting down or uninstalling asks you to choose the simulator first.

## Build

```sh
brew install xcodegen
git clone https://github.com/RaidrDev/SimPilot.git
cd SimPilot
xcodegen generate
xcodebuild -project SimPilot.xcodeproj -scheme SimPilot -configuration Release \
  -derivedDataPath build build
open build/Build/Products/Release/SimPilot.app
```

SimPilot has no Dock icon: look for it in the menu bar. It runs whichever Xcode
`xcode-select -p` points to.

The Xcode project is generated from `project.yml` and is not committed.

## Test

```sh
xcodegen generate
xcodebuild test -project SimPilot.xcodeproj -scheme SimPilot CODE_SIGNING_ALLOWED=NO
```

The tests use a fake `simctl`, so they never boot, change or delete a simulator on your Mac.

## Shared presets: `.simpilot.json`

Keep a file like this next to your project and load it with the import button under **Deep Links** or **Push**.
Right-click a saved link to remove it, or a push preset to edit or remove it.
Entries with the same name replace the saved ones.

```json
{
  "apps": {
    "com.example.app": {
      "deepLinks": [
        { "name": "Profile", "url": "example://profile" }
      ],
      "pushPresets": [
        { "name": "Hello", "payload": { "aps": { "alert": "Hi there" } } }
      ]
    }
  }
}
```

Your own presets are stored in `~/Library/Application Support/SimPilot/presets.json`.

## Good to know

- The language switch passes `-AppleLanguages` and `-AppleLocale` to that launch only. The
  simulator's settings stay as they are.
- Deleting a `UserDefaults` key closes the app first. On a booted simulator the change goes
  through the simulator's own `defaults` tool, so its preferences cache stays in step.
- `simctl` can only reset the keychain of a whole simulator, not of one app.

## How it's built

`Sources/SimPilot/Core` holds everything with behavior, behind the `SimctlExecuting` protocol:
the real implementation runs `xcrun simctl` with `posix_spawn`, and tests swap in a fake.
`UI` is SwiftUI; `App` holds the AppKit parts, mainly the floating panel that follows the Simulator.

## License

[MIT](LICENSE)
