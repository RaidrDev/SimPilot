# SimPilot

A side window for the iOS Simulator: QA toggles, screenshots, app sandbox tools, deep links,
push notifications and disk cleanup. A small, open source alternative to RocketSim, built on
`xcrun simctl`. No Xcode plugin, no Electron, no network.

<img src="docs/panel.png" width="280" alt="The SimPilot side window: toolbar, simulator, app card and quick actions">

## How it looks

When Simulator is in front, SimPilot docks a narrow window beside it, on whichever side has
room. The same actions are in the menu bar item, where you can also turn the side window off
or open it on its own, for instance to boot a simulator.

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
- **Permissions:** grant, revoke or reset photos, location, contacts and the rest.
- **Who is using what:** the menu shows which worktree or agent holds each simulator, and
  cleans up the ones left behind.

Destructive actions ask first. In English and Spanish. Requires macOS 14 or later and Xcode with
an iOS Simulator runtime.

Following the Simulator window needs no permission. Telling several booted simulators apart
does: allow SimPilot in **System Settings → Privacy & Security → Accessibility**, which it uses
only to read Simulator's window title, position and minimized state. A build signed ad hoc (the
default here) loses that permission every time you rebuild.

## For agents: `simpilot`

Several agents on one Mac end up acting on each other's simulators. `simpilot` gives each one
its own, and answers in JSON.

```sh
simpilot claim                        # a temporary iPhone for this git worktree
simpilot install build/MyApp.app
simpilot relaunch --bundle com.example.app --lang es-ES
simpilot shots --bundle com.example.app --out shots --languages en-US,es-ES --sizes standard,max
simpilot release                      # deletes the temporary iPhone
```

Install it from the menu bar item (**Install “simpilot” Command**, to `~/.local/bin`), then paste
**Copy Instructions for Agents** (or `simpilot guide`) into your `CLAUDE.md` or `AGENTS.md`.
`simpilot help` lists every command.

- The owner of a claim is the git worktree the command runs in, or `SIMPILOT_OWNER`.
- A claim is abandoned once its worktree is gone or it has been idle for four hours;
  `simpilot gc` releases those.
- SimPilot only ever deletes simulators it created (named `SimPilot …`).
- Claims are advisory. They stop other `simpilot` commands, not a script calling `simctl` itself.
- Camera can't be granted: `simctl` has no such permission.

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
the real implementation runs `xcrun simctl` with `Process`, and tests swap in a fake.
`UI` is SwiftUI; `App` holds the AppKit parts, mainly the floating panel that follows the Simulator.

## License

[MIT](LICENSE)
