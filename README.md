# SimPilot

**How a coding agent checks that its change to an iOS app really works, and shows you.**

`simpilot` is a command line tool. It gives an agent its own iOS simulator, builds the app, lets
the agent see and drive it, and keeps what it verified as a test. No MCP server, no Mac
permissions, no network; it keeps working while you use the Mac, or with it locked.

```sh
git clone https://github.com/RaidrDev/SimPilot.git && cd SimPilot
./install.sh                          # puts simpilot in ~/.local/bin
simpilot guide >> ~/path/to/your/app/CLAUDE.md
```

Requires macOS 14 or later and Xcode with an iOS Simulator runtime. Nothing else.

To let an agent find it by itself, install it as a skill instead of editing `CLAUDE.md`:
`simpilot guide --skill > .claude/skills/simpilot/SKILL.md`.

## What an agent does with it

```sh
simpilot up                           # in the app's folder: build, install, launch, show the screen
simpilot do 'tap "Add"' 'type Name Milk' 'tap "Save"'
simpilot expect "1 product"
simpilot save flows/add-product.flow
simpilot release                      # deletes its temporary iPhone
```

The screen comes as text, one numbered line per element, so there are no screenshots to read or
coordinates to guess, and after an action only the differences are printed:

```
$ simpilot up
built MyApp in 8 s
launched com.example.app
@1 text "Welcome"
@2 field "Email"
@3 button "Continue" (disabled)

$ simpilot type Email a@b.com
- field "Email"
- button "Continue" (disabled)
+ @2 field "Email" ="a@b.com"
+ @3 button "Continue"
```

- `up` prints only the errors of a failed build.
- `tap`, `type`, `swipe`, `scroll`, `wait`; `do` runs several in one call.
- If the app crashes, the command fails and prints the fatal error.
- `type` only types in text fields. It empties the field first, and fails if the field is covered,
  doesn't take the focus or then holds something else (`--allow-rewrite` for one that rewrites
  what is typed; `do` and the report keep the warning). A password field can't be read back: it is only made sure to be empty before typing.
- `type --submit` presses return only while the keyboard is still on that field (or on one made
  anew with the same identifier and label, placeholder included) and nothing covers it. Otherwise,
  as after an alert or on the next screen, it succeeds and warns that return was not pressed.
- `tap` and `type` fail when another element shares the spot: XCTest can't tell which of the two
  is on top. Look at a `screenshot` and add `--anyway`. Where the layout tells, it goes ahead: bars
  and floating buttons over full-screen lists (see [Limits](#limits) for what counts as full screen), a sheet over the page behind it, a label centred on its button,
  a button inside a field.
- `launch --fresh` starts from a clean install; `open-url`, `push`, `privacy`, `ui` (dark mode,
  Dynamic Type), `defaults`, `screenshot` and `shots` (every language and appearance) cover the rest.
- `simpilot help` lists every command.

## Tests that come out of it

`expect` checks things as the agent goes: text that should be there, `--value 1` for a switch that
is on, `--disabled` for what must not be possible. A check needs the whole label (`--partial` takes
part of it). `--gone` only speaks for what is on screen, and fails while the keyboard hides part of
it. `save` writes down the steps since the last
launch, checks included, and they replay without an agent:

```
launch --bundle com.example.app --fresh
type Email a@b.com
tap Continue
expect "Check your inbox"
```

```sh
simpilot run flows/signup.flow --lang en-US --report build/report
```

What was typed in a password field is not saved: the flow says `${SIMPILOT_SECRET_PASSWORD}` (named
after the field, one per password typed), and `run` reads it from that environment variable and
only types it in a password field. That goes by the field, not by what you type: a password typed
into a field that shows plain text is saved, printed and recorded as written. A flow can't use `--force` or
`--device`, and a `screenshot` step only writes a plain file name into the report's folder (without
`--report` it is skipped). Still,
read a flow from somebody else before running it: it drives the app as written.

The report is a `report.md` with a screenshot of each step. Flows that target
`accessibilityIdentifier`s (`#email`) work in every language; ones that target labels don't.

## Several agents, one Mac

Each git worktree (or `SIMPILOT_OWNER`) gets its own temporary simulator, so agents don't act on
each other's, or on yours.

- A claim is abandoned once its worktree is gone or it has been idle for four hours;
  `simpilot gc` releases those.
- SimPilot only ever deletes simulators it created (named `SimPilot …`).
- `--device` works on a simulator you claimed (`claim --device`); anything else needs `--force`.
- Claims are advisory: they stop other `simpilot` commands, not a script calling `simctl` itself.

## How it works

`Runner/` is a small XCUITest that runs **inside** the simulator and answers on a local port, so
nothing depends on the Simulator window or the pointer. `simpilot` builds it the first time it is
needed (and again after an Xcode update); the first launch on a simulator takes about 20 seconds.
After that, reading the screen takes about half a second and an action one to four. It only obeys
the command that started it, which holds a secret made for that start.

**Use only test passwords, on temporary simulators.** XCTest writes down everything it types,
passwords included, and SimPilot can't stop it:

- While the runner is up (up to 30 minutes after the last command), they are in plain text in its
  results, in SimPilot's private folder. They are deleted when it ends. If it is killed outright,
  they stay until the next command that drives that simulator or `release`. `gc` only releases
  abandoned claims, so it leaves those of a simulator still claimed.
- The simulator's own log keeps them until the simulator is erased or deleted. `release` deletes a
  temporary one; on a simulator of yours they remain.
- Versions before this one left such results in `~/Library/Developer/Xcode/DerivedData`
  (`SimPilotRunner-*`). SimPilot doesn't delete them; remove them yourself.

## Limits

- Native apps (SwiftUI, UIKit). React Native, Expo and Flutter are untested.
- No free coordinate taps or custom gestures.
- What says nothing to accessibility is invisible to XCTest: a plain color or shape, with or
  without a tap gesture, over a button. That includes a banner's background: only the words in it
  are seen, and only if they lie on the spot. A tap there lands on that layer and still succeeds;
  check what it should have done with `expect`.
- If the next screen focuses a field with the same identifier and label (or placeholder) as the one
  typed in, which is gone, it can't be told from that field made anew: `type --submit` presses
  return there, without a warning.
- A list or scroll view counts as full screen from 90 % of the screen's width and height. A button
  hidden *under* one looks like one floating over it, and is tapped: so a panel or dropdown that
  large, lying on a button, receives the tap and the command succeeds.
- `up` and `install` can lose what the app writes to `UserDefaults` just as it goes to the
  background: the app is sent there first, but the new install may replace its data before iOS has
  written it to disk.
- An app that never stops animating makes each step slow, because XCUITest waits for it.
- Creating a simulator sets off macOS indexing, which loads the Mac for a while.
- The runner installs two small apps of its own in the simulator; `simpilot apps` hides them.
- Last tried on a simulator with Xcode 27.3 and iOS 27.3.

## Developing

```sh
swift test                            # uses fakes: never touches a simulator
./install.sh
```

After changing `Runner/project.yml`, run `xcodegen generate` in `Runner/` and commit the project.
[`docs/PRODUCT.md`](docs/PRODUCT.md) says what belongs here, and [`bench/`](bench/README.md) how
to check that a change helps an agent.

## License

[MIT](LICENSE)
