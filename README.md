# SimPilot

A macOS menu bar app for the everyday chores of the iOS Simulator: QA toggles, screenshots,
sandbox inspection, deep links, push notifications and disk cleanup. A small, open source
alternative to RocketSim, built on `xcrun simctl`. No Xcode plugin, no Electron, no network.

<img src="docs/panel.png" width="380" alt="The SimPilot menu bar panel: simulator and app pickers, appearance, Dynamic Type, language, status bar and screenshot buttons">

## What it does

- **Simulators and apps:** pick an iOS simulator, boot it or shut it down, and pick one of its
  user-installed apps.
- **One-click QA:** light or dark appearance; Dynamic Type at Standard, Large or the largest
  accessibility size; relaunch the app in `en-US`, `es-ES` or any language you type; a clean
  status bar for screenshots (9:41, full battery and signal) and back.
- **Screenshots:** straight to the clipboard, or saved as PNG.
- **App sandbox:** open the data container in Finder, browse and delete `UserDefaults` keys,
  reset the simulator's keychain, uninstall the app.
- **Quick tests:** deep and universal links with favorites per app; simulated push
  notifications with an editable JSON payload and saved presets.
- **Disk cleanup:** see what each simulator takes up, delete the unavailable ones, or delete a
  shut down one. Destructive actions ask first.

In English and Spanish. Requires macOS 14 or later and Xcode with an iOS Simulator runtime.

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

Keep a file like this next to your project and load it from **Test → Import .simpilot.json…**.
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
the real implementation runs `xcrun simctl` with `Process`, and tests swap in a fake.
`UI` is SwiftUI inside a `MenuBarExtra` window, with AppKit only where SwiftUI falls short.

## License

[MIT](LICENSE)
