# SimPilot

Gives a coding agent its own iOS simulator, and lets it build the app, see it, drive it and keep
what it verified as a test. One command line tool, `simpilot`. No MCP server, no Mac permissions,
no network, and it keeps working while you use the Mac or with it locked.

```sh
brew install xcodegen
git clone https://github.com/RaidrDev/SimPilot.git && cd SimPilot
./install.sh                          # puts simpilot in ~/.local/bin
simpilot guide >> ~/path/to/your/app/CLAUDE.md
```

Requires macOS 14 or later and Xcode with an iOS Simulator runtime.

Several agents on one Mac end up acting on each other's simulators; each gets its own.

```sh
simpilot up                           # in your app's folder: build, install, launch, show the screen
simpilot do 'tap "Sign in"' 'type Email a@b.com' 'tap Continue'
simpilot expect "Welcome"
simpilot save flows/signin.flow
simpilot shots --bundle com.example.app --out shots --languages en-US,es-ES --sizes standard,max
simpilot release                      # deletes the temporary iPhone
```

### Seeing and driving the app

An agent reads the screen as text, one numbered line per element, so it doesn't need screenshots
or coordinates:

```
$ simpilot launch --bundle com.example.app
@1 text "Welcome"
@2 field "Email" #email
@3 button "Continue" #continue (disabled)

$ simpilot type "#email" "a@b.com"
- field "Email" #email
- button "Continue" #continue (disabled)
+ @2 field "Email" #email ="a@b.com"
+ @3 button "Continue" #continue
```

After an action only the differences are printed, and `do` runs several steps in one call. `up`
prints only the errors of a failed build. `look` takes about half a second, an action one to four. There is also `type --submit`, `scroll`,
`swipe` and `wait`. If the app crashes, the command fails and prints the fatal error.

This works through a small runner, an XCUITest that runs **inside** the simulator. It doesn't
use the Simulator window, the pointer or any Mac permission, so you can keep working and several
agents can drive their own simulators at once. `simpilot` builds it the first time it is needed
(and again after an Xcode update); the first launch on a simulator takes about 20 seconds.

### Flows

An agent checks things as it goes with `expect` (`expect "Sound" --value 1` for a switch that is
on), and `simpilot save flows/signup.flow` writes down the steps since the last launch, checks
included. It replays without an agent:

```
launch --bundle com.example.app --fresh
type "#email" "a@b.com"
tap "#continue"
expect "Check your inbox"
```

```sh
simpilot run flows/signup.flow --lang en-US --report build/report
```

The report is a `report.md` with a screenshot of each step, for you to look over what the agent
did. Flows that target `#identifiers` work in every language; ones that target labels don't.

### Limits

- No free coordinate taps or custom gestures yet: you act on elements, and `scroll` drags.
- An app that never stops animating can make each step slow, because XCUITest waits for it.
- The runner installs two small apps of its own in the simulator; `simpilot apps` hides them.
- Tested with Xcode 26.3 and iOS 26.2.

### Claims

Tell your agent with `simpilot guide >> CLAUDE.md` (or `AGENTS.md`), or as a skill it picks up by
itself: `simpilot guide --skill > .claude/skills/simpilot/SKILL.md`. `simpilot help` lists every
command. The menu bar app can install the command too.

- The owner of a claim is the git worktree the command runs in, or `SIMPILOT_OWNER`.
- A claim is abandoned once its worktree is gone or it has been idle for four hours;
  `simpilot gc` releases those.
- SimPilot only ever deletes simulators it created (named `SimPilot …`).
- Claims are advisory. They stop other `simpilot` commands, not a script calling `simctl` itself.
- Camera can't be granted: `simctl` has no such permission.

## The menu bar app (optional)

A side window for the Simulator with QA toggles, screenshots, sandbox tools, deep links, push
notifications and disk cleanup, and a menu showing which agent holds each simulator. It is for
you; agents don't need it.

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

# SimPilot

A side window for the iOS Simulator: QA toggles, screenshots, app sandbox tools, deep links,
push notifications and disk cleanup. A small, open source alternative to RocketSim, built on
`xcrun simctl`. No Xcode plugin, no Electron, no network.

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
