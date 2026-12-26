import Foundation

/// The `simpilot` command. Answers are JSON or, for the screen and errors, plain lines.
struct AgentCLI: Sendable {
    let claims: ClaimService
    let owner: String
    let directory: URL
    var ui: SimulatorUI?
    var tools: ToolRunning = ProcessTools()
    var environment: [String: String] = ProcessInfo.processInfo.environment
    /// The password a flow's `type` step stands for; only a password field gets it.
    var secret: String?
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private var service: SimulatorService { claims.service }

    struct Output: Equatable {
        /// What gets printed: JSON, or plain lines for the screen commands and for errors.
        let text: String
        let status: Int32

        var message: String {
            text.hasPrefix("error: ") ? String(text.dropFirst(7)) : text
        }
    }

    /// A failed flow is an answer too, with a failing exit status.
    struct FlowOutcome {
        let text: String
        let passed: Bool
    }

    struct UsageError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let guide = """
    ## Simulators: use `simpilot`
    Other agents share this Mac. Never act on `booted` or on a simulator you did not claim.

    Your simulator belongs to the git project (or folder) you run `simpilot` in: stay in it, or \
    set `SIMPILOT_OWNER`.

    1. `simpilot claim` gives you your own simulator (creates and boots a temporary iPhone) and \
    prints its `udid`. Running it again returns the same one. Use that udid with xcodebuild.
    2. In the app's project folder, `simpilot up` builds it, installs it, launches it and prints \
    the screen (it claims for you). Run it again after changing code. With a built app: \
    `simpilot install <App.app>`, then `simpilot launch --bundle <id>`.
       `up` and `install` can lose what the app writes to UserDefaults just as it goes to the \
    background: don't count on it being there afterwards.
    3. Drive it. No screenshots needed: each command prints only what changed. The first launch on \
    a simulator takes about 20 s; after that each step takes a few seconds.
       `simpilot tap "Continue"`, `tap #identifier`, `tap @4`, `type #email "a@b.com" --submit`, \
    `scroll down`, `swipe left "Milk"`, `do 'tap Add' 'type Name Milk' 'tap Save'`, `wait "Welcome"`, `look`. `launch --fresh` starts from a clean install.
       `tap` and `type` refuse a spot that another element shares: look at a `screenshot`, and add \
    `--anyway` if yours is on top. `type` fails if the field then holds something else; \
    `--allow-rewrite` is for fields that reformat. `--submit` warns instead of pressing return when \
    the keyboard has left the field (an alert, another screen), but a next screen whose focused field has \
    the same identifier and label or placeholder does receive return. What says nothing to accessibility (a plain \
    color or background) can't be seen, and a button hidden under a full-screen list (90 % of the \
    screen's width and height or more counts, panels included) is taken for one floating over it: check what a tap should have done with `expect`.
       If the app crashes, the command fails and prints the fatal error.
       `simpilot logs` shows what the app itself logged.
    4. Keep what you verified as a test: check it as you go with `simpilot expect "Welcome"` or \
    `expect "Sound" --value 1` or `expect Save --disabled`, then `simpilot save flows/signup.flow`. Expect what should be \
    true, not what a bug shows. Checks need the whole label (`--partial` for part of it); with \
    the keyboard up, `submit` before checking that something is `--gone`. `simpilot run flows/signup.flow --report build/report` replays it; \
    start it with `launch --bundle <id> --fresh` so it runs from a clean install.
       Only type test passwords, and on your temporary simulator: it logs what is typed. \
    What is typed in a password field is not saved: a flow says `${SIMPILOT_SECRET_…}`, so set those variables before \
    `run`. They are only typed in password fields. A flow's screenshots are kept only with `--report`.
    5. Also: `open-url`, `push`, `privacy grant|revoke|reset`, `ui --appearance dark --text-size max`, \
    `status-bar clean`, `screenshot <file.png>`, `shots` for every language and appearance.
    6. `simpilot release` when you finish: it deletes the temporary simulator.

    Give your own views `accessibilityIdentifier`s: they keep flows working in every language.
    `simpilot help` lists every option.
    """

    /// The guide as a skill file, so an agent finds `simpilot` when the task calls for it.
    static let skill = """
    ---
    name: simpilot
    description: Run, see and drive an iOS app in a simulator. Use whenever an iOS app has to be \
    built and tried, a bug reproduced, a screen or flow verified, or screenshots taken.
    ---

    """ + guide

    static let help = """
    simpilot <command> [options]

    Simulators
      list                                   Simulators and who holds them
      claim [--device <udid|name>] [--type "iPhone 17"] [--purpose <text>] [--no-boot]
      release [--device <udid|name>]         Yours, or the named one
      gc                                     Release abandoned claims

    From source to screen
      up [--scheme <s>] [--fresh]            In a project folder: claims a simulator, builds,
                                             installs, launches and prints the screen. A failed
                                             build prints only its errors. --project/--workspace
                                             when there are several

    App
      install <App.app>
      launch --bundle <id> [--fresh]         --fresh reinstalls first: no data, no permissions
      relaunch --bundle <id> --lang <tag>
      terminate | uninstall --bundle <id>
      apps                                   User apps on your simulator

    Screen (plain text answers)
      look [--match <text>]                  What is on screen, one numbered line each
      tap <target> [--if-present] [--anyway] Target: "Label", #identifier or @number. Switches flip
                                             --if-present: for dialogs that may not show up
                                             --anyway: even if another element shares the spot
      type <target> <text> [--submit]        Replaces the field's text; --submit presses return.
                                             Enters any text, even what the keyboard shown can't.
                                             Fails if the field then holds something else
                                             (--allow-rewrite: for fields that rewrite it)
                                             --anyway: even if another element shares the spot
      submit                                 Presses the keyboard's return key
      scroll up|down|left|right [--in <target>]
                                             Shows what lies that way
      swipe up|down|left|right <target>      Moves the finger that way: `swipe left` on a row
                                             reaches its delete action
      do "<command>" "<command>" …           Several steps at once; prints what changed overall:
                                             do 'type Email a@b.com' 'tap Continue'
      wait <target> [--gone] [--partial] [--timeout <seconds>]
      expect <target> [--value <v>] [--gone] [--enabled|--disabled] [--partial]
                                             Checks it (for up to 5 s) and records the check:
                                             `expect "Sound" --value 1` for a switch that is on,
                                             `expect Save --disabled` for what must not be possible

    Targets match, in this order: exact label, identifier, a field's content, label ignoring
    case, part of a label. Controls win over text. Several matches are an error: use @n.
    `wait` and `expect` need the whole label (--partial takes part of it). With --gone, any label
    holding the text counts as still there, and it fails while the keyboard hides part of the
    screen. Only what is on screen is seen: scrolled away is not the same as gone.
      logs [--last 2m] [--match <text>]      What the app itself logged

    Flows
      save <file>                            The steps since the last launch, `expect`s included
      run <file> [--lang <tag>] [--report <dir>]
                                             Lines are commands, as typed here

    State and tools
      open-url <url>
      push <payload.json> --bundle <id>
      privacy grant|revoke|reset <service> --bundle <id>
      defaults list | delete <key>  --bundle <id>
      ui [--appearance light|dark] [--text-size standard|large|max]
      status-bar clean|restore
      screenshot <file.png>
      shots --bundle <id> --out <dir> [--languages a,b] [--appearances light,dark]
            [--sizes standard,large,max] [--wait <seconds>]
      guide [--skill]                        Instructions for CLAUDE.md or AGENTS.md, or as a skill

      --device <udid|name> targets a simulator other than your latest; it must be claimed by you.
      --force acts on one you have not claimed.
      What is typed in a password field is saved as ${SIMPILOT_SECRET_…}: set it to `run`.
      A flow can't use --force or --device; its screenshots go into the --report folder, and are
      skipped without one.
      SIMPILOT_OWNER overrides the owner, which is otherwise the current git worktree.
    """

    func run(_ arguments: [String]) async -> Output {
        do {
            let arguments = try CLIArguments(arguments)
            switch arguments.word(0) {
            case nil, "help": return Output(text: Self.help, status: 0)
            case "guide": return Output(text: arguments.flag("skill") ? Self.skill : Self.guide, status: 0)
            default:
                let result = try await execute(arguments)
                if let lines = result as? String { return Output(text: lines, status: 0) }
                if let flow = result as? FlowOutcome { return Output(text: flow.text, status: flow.passed ? 0 : 1) }
                return Output(text: Self.encode(result), status: 0)
            }
        } catch let error as UsageError {
            return Output(text: "error: " + error.message, status: 64)
        } catch let error as PlainError {
            return Output(text: "error: " + error.message, status: 1)
        } catch let error as ScreenError {
            // Plain lines, like the answers it stands in for.
            return Output(text: "error: " + error.localizedDescription, status: 1)
        } catch {
            return Output(text: "error: " + error.localizedDescription, status: 1)
        }
    }

    private func execute(_ arguments: CLIArguments) async throws -> Any {
        let command = arguments.word(0) ?? ""
        switch command {
        case "list":
            let held = try claims.registry.claims()
            return try await service.devices().filter { $0.isAvailable && $0.isIOS }.map { device in
                Self.describe(device, held.first { $0.udid == device.udid }, me: owner, now: claims.now())
            }
        case "claim":
            let (claim, device) = try await claimed(arguments)
            return Self.describe(device, claim, me: owner, now: claims.now())
        case "up":
            return try await up(arguments)
        case "release":
            let udid = try await arguments["device"].asyncMap {
                try await claims.device(
                    owner: owner, query: $0, force: arguments.flag("force"), releasing: true).udid
            }
            let me = owner
            let released = try await claims.release(stopping: stopRunner) { claim in
                if let udid { claim.udid == udid } else { claim.owner == me }
            }
            forget(released.map(\.udid))
            return ["released": released.map(\.udid)]
        case "gc":
            let released = try await claims.collectGarbage(stopping: stopRunner).map(\.udid)
            forget(released)
            return ["released": released]
        default:
            return try await onDevice(command, arguments)
        }
    }

    /// The caller's simulator, claimed and booted.
    func claimed(_ arguments: CLIArguments) async throws -> (Claim, SimDevice) {
        var (claim, device) = try await claims.claim(
            owner: owner, device: arguments["device"], deviceType: arguments["type"],
            purpose: arguments["purpose"])
        if !arguments.flag("no-boot"), !device.isBooted {
            try await service.boot(device.udid)
            if claim.temporary {
                await service.silenceKeyboardTips(on: device.udid)
                await service.silencePasswordPrompts(on: device.udid)
            }
            device = try ClaimService.find(device.udid, in: await service.devices())
        }
        return (claim, device)
    }

    private func bundle(ofAppAt app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String
    }

    /// A runner still up would boot again the simulator that is being shut down to be deleted.
    private var stopRunner: @Sendable (String) -> Void {
        let ui = ui
        return { ui?.stop(udid: $0) }
    }

    private func forget(_ udids: [String]) {
        for udid in udids {
            SessionStore(registry: claims.registry).forget(udid)
        }
    }

    private func onDevice(_ command: String, _ arguments: CLIArguments) async throws -> Any {
        // Checked before the device is looked up, so a typo never touches a claim.
        let known = Self.screenCommands.contains(command) || ["run", "save", "do"].contains(command)
        let action = known ? nil : try parse(command, arguments)
        let device = try await claims.device(
            owner: owner, query: arguments["device"], force: arguments.flag("force"))
        if command == "do" { return try await runSteps(arguments, on: device) }
        if command == "run" { return try await runFlow(arguments, on: device) }
        if command == "save" { return try saveFlow(arguments, on: device) }
        guard let action else { return try await screenCommand(command, arguments, on: device) }
        // The runner takes the screen while it starts, so it goes first. If it can't, the app
        // still launches, and reading the screen says why. Whatever closes the app sends it to
        // the background first, so it saves what it has.
        let closing: String? = switch command {
        case "terminate": arguments["bundle"]
        case "defaults" where arguments.word(1) == "delete": arguments["bundle"]
        // Unknown when the .app can't be read: then it may well be the one in front.
        case "install": arguments.word(1).map { bundle(ofAppAt: url($0)) ?? "" }
        default: nil
        }
        // Only for the app in use: leaving it for another one's sake would change the screen.
        let driven = SessionStore(registry: claims.registry).load(device.udid).app
        if let closing, device.isBooted, driven == nil || closing.isEmpty || closing == driven {
            try await ui?.leaveApp(closing.isEmpty ? nil : closing, on: device)
        }
        if command == "launch" || command == "relaunch" {
            if arguments.flag("fresh") {
                // Erasing an app's data is only free on a simulator made for this.
                let temporary = try claims.registry.claims().contains { $0.udid == device.udid && $0.temporary }
                guard temporary || arguments.flag("force") else {
                    throw UsageError(message: "--fresh erases the app's data, and \(device.name) is not a temporary "
                        + "simulator. Add --force if that is what you want.")
                }
                try await service.reinstall(try arguments.option("bundle"), on: device.udid)
            }
            try await ui?.leaveApp(arguments["bundle"], on: device)
        }
        var result = try await action(device)

        switch command {
        case "install":
            if let closing { try closed(closing, on: device) }
        case "launch":
            let bundle = try arguments.option("bundle")
            return try await opened(bundle, on: device, step: ["launch", "--bundle", bundle]
                + (arguments.flag("fresh") ? ["--fresh"] : []))
        case "relaunch":
            let bundle = try arguments.option("bundle")
            return try await opened(bundle, on: device, step: [
                "relaunch", "--bundle", bundle, "--lang", try arguments.option("lang")]
                + (arguments.flag("fresh") ? ["--fresh"] : []))
        case "terminate", "uninstall":
            try closed(try arguments.option("bundle"), on: device)
        case "defaults" where arguments.word(1) == "delete":
            // Closed so it reads the change: not a crash for the next command to report.
            try closed(try arguments.option("bundle"), on: device)
        case "open-url", "push", "privacy", "ui", "status-bar":
            try record(arguments.original, on: device)
        case "screenshot":
            try recordScreenshot(url(try arguments.required(1, "the PNG to write")).lastPathComponent, on: device)
        default:
            break
        }
        result["udid"] = device.udid
        return result
    }

    private typealias Action = @Sendable (SimDevice) async throws -> [String: Any]

    private func parse(_ command: String, _ arguments: CLIArguments) throws -> Action {
        let service = service
        switch command {
        case "apps":
            return { device in
                ["apps": try await service.userApps(on: device.udid).map {
                    ["bundle": $0.bundleIdentifier, "name": $0.name]
                }]
            }
        case "install":
            let app = url(try arguments.required(1, "the path of an .app"))
            return { try await service.install(app, on: $0.udid); return ["installed": app.path] }
        case "launch", "terminate", "uninstall":
            let bundle = try arguments.option("bundle")
            return { device in
                switch command {
                case "launch":
                    // From the start every time, so a saved flow begins where it did.
                    await service.terminate(bundle, on: device.udid)
                    try await service.launch(bundle, on: device.udid)
                case "terminate": try await service.stop(bundle, on: device.udid)
                default: try await service.uninstall(bundle, on: device.udid)
                }
                return ["bundle": bundle]
            }
        case "relaunch":
            let bundle = try arguments.option("bundle")
            let language = try Self.language(try arguments.option("lang"))
            return { device in
                try await service.relaunch(bundle, on: device.udid, language: language)
                return ["bundle": bundle, "lang": language.tag]
            }
        case "open-url":
            let text = try arguments.required(1, "a URL")
            guard let link = URL(string: text), link.scheme != nil else {
                throw UsageError(message: "“\(text)” is not a full URL.")
            }
            return { try await service.open(link, on: $0.udid); return ["url": text] }
        case "push":
            let file = url(try arguments.required(1, "a payload file"))
            let bundle = try arguments.option("bundle")
            return { device in
                let payload = try PushPayload.validate(String(contentsOf: file, encoding: .utf8))
                try await service.push(payload, to: bundle, on: device.udid)
                return ["bundle": bundle]
            }
        case "privacy":
            guard let action = PrivacyAction(rawValue: try arguments.required(1, "grant, revoke or reset")),
                  let kind = PrivacyService(rawValue: try arguments.required(2, "a service"))
            else {
                throw UsageError(message: "Use privacy grant|revoke|reset with one of: "
                    + PrivacyService.allCases.map(\.rawValue).joined(separator: ", "))
            }
            let bundle = try arguments.option("bundle")
            return { device in
                try await service.privacy(action, kind, of: bundle, on: device.udid)
                return ["privacy": kind.rawValue, "action": action.rawValue]
            }
        case "defaults":
            return try defaults(arguments)
        case "ui":
            let appearance = try arguments["appearance"].map(Self.appearance)
            let size = try arguments["text-size"].map(Self.size)
            return { device in
                if let appearance { try await service.setAppearance(appearance, on: device.udid) }
                if let size { try await service.setContentSize(size, on: device.udid) }
                return ["appearance": try await service.appearance(of: device.udid)?.rawValue ?? "unknown",
                        "textSize": try await service.contentSize(of: device.udid)?.rawValue ?? "other"]
            }
        case "status-bar":
            let mode = try arguments.required(1, "clean or restore")
            guard ["clean", "restore"].contains(mode) else { throw UsageError(message: "Use status-bar clean|restore.") }
            return { device in
                if mode == "clean" { try await service.cleanStatusBar(on: device.udid) }
                else { try await service.restoreStatusBar(on: device.udid) }
                return ["statusBar": mode]
            }
        case "screenshot":
            let file = url(try arguments.required(1, "the PNG to write"))
            return { device in
                try await service.screenshot(of: device.udid, to: file)
                return ["file": file.path]
            }
        case "shots":
            return try shots(arguments)
        default:
            throw UsageError(message: "Unknown command “\(command)”. Run `simpilot help`.")
        }
    }

    private func defaults(_ arguments: CLIArguments) throws -> Action {
        let verb = try arguments.required(1, "list or delete")
        let key = verb == "delete" ? try arguments.required(2, "a key") : nil
        guard verb == "list" || verb == "delete" else { throw UsageError(message: "Use defaults list|delete.") }
        let bundle = try arguments.option("bundle")
        let service = service
        return { device in
            let store = UserDefaultsStore(simctl: service.simctl)
            // The app writes there, and may have linked its preferences to any file of the Mac.
            let plist = try UserDefaultsStore.containedPlistURL(
                container: try await service.dataContainer(of: bundle, on: device.udid),
                bundleIdentifier: bundle)
            if let key {
                await service.terminate(bundle, on: device.udid)
                try await store.delete(key, at: plist, device: device)
                return ["deleted": key]
            }
            let entries = try await store.entries(at: plist, device: device)
            return ["defaults": Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.preview) })]
        }
    }

    /// Every language × appearance × text size, with a clean status bar, then as it was before.
    private func shots(_ arguments: CLIArguments) throws -> Action {
        let bundle = try arguments.option("bundle")
        let folder = url(try arguments.option("out"))
        let languages = try arguments.list("languages", default: "en-US,es-ES").map(Self.language)
        let appearances = try arguments.list("appearances", default: "light,dark").map(Self.appearance)
        let sizes = try arguments.list("sizes", default: "standard").map { ($0, try Self.size($0)) }
        guard let seconds = Double(arguments["wait"] ?? "2"), (0...60).contains(seconds) else {
            throw UsageError(message: "--wait takes seconds, from 0 to 60.")
        }
        let service = service
        let pause = pause
        let ui = ui
        return { device in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let appearanceBefore = try? await service.appearance(of: device.udid)
            let sizeBefore = try? await service.contentSize(of: device.udid)
            func putBack() async {
                if let appearanceBefore { try? await service.setAppearance(appearanceBefore, on: device.udid) }
                if let sizeBefore { try? await service.setContentSize(sizeBefore, on: device.udid) }
                try? await service.restoreStatusBar(on: device.udid)
            }
            var files: [String] = []
            do {
                try await service.cleanStatusBar(on: device.udid)
                for language in languages {
                    for appearance in appearances {
                        for (name, size) in sizes {
                            try await service.setAppearance(appearance, on: device.udid)
                            try await service.setContentSize(size, on: device.udid)
                            try await ui?.leaveApp(bundle, on: device)
                            try await service.relaunch(bundle, on: device.udid, language: language)
                            // Time for the first screen to appear.
                            try await pause(.seconds(seconds))
                            let file = folder.appendingPathComponent(
                                "\(language.tag)_\(appearance.rawValue)_\(name).png")
                            try await service.screenshot(of: device.udid, to: file)
                            files.append(file.path)
                        }
                    }
                }
            } catch {
                await putBack()
                throw error
            }
            await putBack()
            return ["files": files]
        }
    }

    func url(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: directory).standardizedFileURL
    }

    private static func language(_ tag: String) throws -> AppLanguage {
        guard let language = AppLanguage(custom: tag) else {
            throw UsageError(message: "“\(tag)” is not a language tag.")
        }
        return language
    }

    private static func appearance(_ name: String) throws -> Appearance {
        guard let appearance = Appearance(rawValue: name) else {
            throw UsageError(message: "Appearance is light or dark, not “\(name)”.")
        }
        return appearance
    }

    private static func size(_ name: String) throws -> ContentSizePreset {
        switch name {
        case "standard": .standard
        case "large": .larger
        case "max": .accessibilityMax
        default: throw UsageError(message: "Text size is standard, large or max, not “\(name)”.")
        }
    }

    private static func describe(_ device: SimDevice, _ claim: Claim?, me: String, now: Date) -> [String: Any] {
        var result: [String: Any] = [
            "udid": device.udid, "name": device.name, "runtime": device.runtimeName, "state": device.state,
        ]
        if let claim {
            result["owner"] = claim.ownerLabel
            result["mine"] = claim.owner == me
            result["temporary"] = claim.temporary
            result["stale"] = claim.isStale(now: now)
            result["purpose"] = claim.purpose
        }
        return result
    }

    private static func encode(_ value: Any) -> String {
        let data = try? JSONSerialization.data(
            withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// Positional words, `--name value` options and `--name` flags.
struct CLIArguments {
    private static let flags: Set<String> = ["force", "no-boot", "gone", "partial", "submit", "fresh", "if-present", "anyway", "allow-rewrite", "skill", "enabled", "disabled"]
    private static let options: Set<String> = [
        "device", "type", "purpose", "bundle", "lang", "appearance", "text-size",
        "out", "languages", "appearances", "sizes", "wait", "match", "in", "timeout", "report", "last", "value", "scheme", "project", "workspace",
    ]
    private var words: [String] = []
    private var values: [String: String] = [:]
    /// As typed, without the words that only say where to run.
    private(set) var original: [String] = []

    init(_ arguments: [String]) throws {
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            // After `--`, everything is a plain word: text to type may start with dashes.
            if argument == "--" {
                words += remaining
                original += [argument] + remaining
                break
            }
            guard argument.hasPrefix("--") else {
                words.append(argument)
                original.append(argument)
                continue
            }
            var name = String(argument.dropFirst(2))
            // `--in=--label` is how a value that starts with dashes is given.
            let parts = name.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2, Self.options.contains(String(parts[0])) {
                name = String(parts[0])
                values[name] = String(parts[1])
                if name != "device" { original.append(argument) }
                continue
            }
            if Self.flags.contains(name) {
                values[name] = ""
                if name != "force" { original.append(argument) }
            } else if Self.options.contains(name), let value = remaining.popFirst(), !value.hasPrefix("--") {
                values[name] = value
                if name != "device" { original += [argument, value] }
            } else {
                throw AgentCLI.UsageError(message: Self.options.contains(name)
                    ? "\(argument) needs a value." : "Unknown option \(argument).")
            }
        }
    }

    subscript(name: String) -> String? { values[name] }
    func flag(_ name: String) -> Bool { values[name] != nil }
    func word(_ index: Int) -> String? { words.indices.contains(index) ? words[index] : nil }

    func required(_ index: Int, _ what: String) throws -> String {
        guard let word = word(index) else { throw AgentCLI.UsageError(message: "Missing \(what).") }
        return word
    }

    func option(_ name: String) throws -> String {
        guard let value = values[name] else { throw AgentCLI.UsageError(message: "Missing --\(name).") }
        return value
    }

    func list(_ name: String, default fallback: String) -> [String] {
        (values[name] ?? fallback).split(separator: ",").map(String.init)
    }
}

private extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        if let value = self { try await transform(value) } else { nil }
    }
}
