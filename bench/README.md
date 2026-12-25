# Would an agent use it?

A small app with known bugs, to check that `simpilot` helps an agent and doesn't just add
commands. Give a fresh agent the built `.app`, the account `ana@example.com` / `despensa123` and
this checklist, once with `simpilot` and once without, and compare bugs found, tool calls,
tokens and time. Don't let the agent read this folder.

1. A wrong password shows an error, the right one gets in.
2. Adding a product, odd input included.
3. The count in the list header stays right when adding and deleting.
4. The switch in Ajustes keeps its value after a relaunch.
5. Leave something that re-runs the happy path.

```sh
xcodegen generate && xcodebuild -scheme Despensa -destination 'generic/platform=iOS Simulator' -derivedDataPath dd build
```

Planted: saving with an empty quantity crashes, the header count ignores deletions, the switch
is not saved. Found on the way: deleting the last row crashes.

## Results, 25 December 2026

| | bugs planted | tool calls | tokens | minutes |
|---|---|---|---|---|
| without `simpilot` | 3/3, and the delete crash | 47 | 91k | 19.5 |
| with, first version | 3/3 | 34 | 69k | 7.8 |
| with, after fixing what that agent hit | 3/3 | 21 | 59k | 9.3 |

One run each, on a loaded Mac; the first two ran at the same time.
