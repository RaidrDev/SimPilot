# What SimPilot is

**`simpilot` is how a coding agent checks that its change to an iOS app really works, and
shows it.** The agent uses it. A person reads the evidence.

## The loop

1. `up`: from source to the app on screen, on a simulator of the agent's own.
2. `do` and `expect`: use the app and check what should happen, and what must not be possible.
3. `save`: what was checked becomes a test that runs without the agent.
4. `run --report`: screenshots and a verdict, to review or to paste in a pull request.

## Rules

- **Never lie.** If something could not be done, fail and show why. A command that looks like
  it worked and didn't is the worst bug this project can have.
- **Cost little.** Text before screenshots, only what changed, only the errors of a build.
- **Stay out of the way.** No Mac permissions, works with the Mac locked, never touches
  simulators it didn't claim.
- **No setup.** Installing needs Xcode. An agent understands it from `simpilot guide`.

## In scope

Native iOS apps (SwiftUI and UIKit) in the simulator, on macOS. Open source, for anyone.

## Not in scope

A window or menu for people, React Native / Expo / Flutter (for now), Android, physical devices,
a cloud service, and AI inside the tool: the agent brings that.

## Does a change belong?

A fresh agent with the same task must do better, or cheaper, with it than without it
(see [`bench/`](../bench/README.md)). If it doesn't help an agent verify a change, it stays out.
