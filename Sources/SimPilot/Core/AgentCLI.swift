import Foundation

/// The `simpilot` command. Every answer is one JSON value, so an agent can read it.
struct AgentCLI: Sendable {
    let claims: ClaimService
    let owner: String
    let directory: URL
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private var service: SimulatorService { claims.service }

    struct Output: Equatable {
        let json: String
        let status: Int32
    }

    struct UsageError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let guide = """
    ## Simulators: use `simpilot`
    Other agents share this Mac. Never act on `booted` or on a simulator you did not claim.

    1. `simpilot claim` gives you your own simulator (creates and boots a temporary iPhone) and \
    prints its `udid`. Running it again returns the same one. Use that udid with xcodebuild.
    2. Act on it: `simpilot install <App.app>`, `launch|relaunch|terminate --bundle <id>`, \
    `open-url <url>`, `push <file.json> --bundle <id>`, `privacy grant|revoke|reset <service> --bundle <id>`, \
    `ui --appearance dark --text-size max`, `status-bar clean|restore`, `screenshot <file.png>`, \
    `defaults list|delete <key> --bundle <id>`.
    3. Screenshots of every variant: `simpilot shots --bundle <id> --out <dir> \
    --languages en-US,es-ES --appearances light,dark --sizes standard,max`.
    4. `simpilot release` when you finish: it deletes the temporary simulator.

    `simpilot list` shows who holds what. `simpilot help` lists every option. All output is JSON.
    """

    static let help = """
    simpilot <command> [options]

      list                                   Simulators and who holds them
      claim [--device <udid|name>] [--type "iPhone 17"] [--purpose <text>] [--no-boot]
      release [--device <udid|name>]         Yours, or the named one
      gc                                     Release abandoned claims
      apps                                   User apps on your simulator
      install <App.app>
      launch | terminate | uninstall --bundle <id>
      relaunch --bundle <id> --lang <tag>
      open-url <url>
      push <payload.json> --bundle <id>
      privacy grant|revoke|reset <service> --bundle <id>
      defaults list | delete <key>  --bundle <id>
      ui [--appearance light|dark] [--text-size standard|large|max]
      status-bar clean|restore
      screenshot <file.png>
      shots --bundle <id> --out <dir> [--languages a,b] [--appearances light,dark]
            [--sizes standard,large,max] [--wait <seconds>]
      guide                                  Instructions to paste into CLAUDE.md or AGENTS.md

      --device <udid|name> targets a simulator other than yours; --force ignores another claim.
      SIMPILOT_OWNER overrides the owner, which is otherwise the current git worktree.
    """

    func run(_ arguments: [String]) async -> Output {
        do {
            let arguments = try Arguments(arguments)
            switch arguments.word(0) {
            case nil, "help": return Output(json: Self.help, status: 0)
            case "guide": return Output(json: Self.guide, status: 0)
            default: return Output(json: Self.encode(try await execute(arguments)), status: 0)
            }
        } catch let error as UsageError {
            return Output(json: Self.encode(["error": error.message]), status: 64)
        } catch {
            return Output(json: Self.encode(["error": error.localizedDescription]), status: 1)
        }
    }

    private func execute(_ arguments: Arguments) async throws -> Any {
        let command = arguments.word(0) ?? ""
        switch command {
        case "list":
            let held = try claims.registry.claims()
            return try await service.devices().filter { $0.isAvailable && $0.isIOS }.map { device in
                Self.describe(device, held.first { $0.udid == device.udid }, me: owner, now: claims.now())
            }
        case "claim":
            var (claim, device) = try await claims.claim(
                owner: owner, device: arguments["device"], deviceType: arguments["type"],
                purpose: arguments["purpose"])
            if !arguments.flag("no-boot"), !device.isBooted {
                try await service.boot(device.udid)
                device = try ClaimService.find(device.udid, in: await service.devices())
            }
            return Self.describe(device, claim, me: owner, now: claims.now())
        case "release":
            let udid = try await arguments["device"].asyncMap {
                try await claims.device(owner: owner, query: $0, force: arguments.flag("force")).udid
            }
            let me = owner
            let released = try await claims.release { claim in
                if let udid { claim.udid == udid } else { claim.owner == me }
            }
            return ["released": released.map(\.udid)]
        case "gc":
            return ["released": try await claims.collectGarbage().map(\.udid)]
        default:
            return try await onDevice(command, arguments)
        }
    }

    private func onDevice(_ command: String, _ arguments: Arguments) async throws -> Any {
        // Checked before the device is looked up, so a typo never touches a claim.
        let action = try parse(command, arguments)
        let device = try await claims.device(
            owner: owner, query: arguments["device"], force: arguments.flag("force"))
        var result = try await action(device)
        result["udid"] = device.udid
        return result
    }

    private typealias Action = @Sendable (SimDevice) async throws -> [String: Any]

    private func parse(_ command: String, _ arguments: Arguments) throws -> Action {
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
                case "launch": try await service.launch(bundle, on: device.udid)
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

    private func defaults(_ arguments: Arguments) throws -> Action {
        let verb = try arguments.required(1, "list or delete")
        let key = verb == "delete" ? try arguments.required(2, "a key") : nil
        guard verb == "list" || verb == "delete" else { throw UsageError(message: "Use defaults list|delete.") }
        let bundle = try arguments.option("bundle")
        let service = service
        return { device in
            let store = UserDefaultsStore(simctl: service.simctl)
            let plist = UserDefaultsStore.plistURL(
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
    private func shots(_ arguments: Arguments) throws -> Action {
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

    private func url(_ path: String) -> URL {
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
private struct Arguments {
    private static let flags: Set<String> = ["force", "no-boot"]
    private static let options: Set<String> = [
        "device", "type", "purpose", "bundle", "lang", "appearance", "text-size",
        "out", "languages", "appearances", "sizes", "wait",
    ]
    private var words: [String] = []
    private var values: [String: String] = [:]

    init(_ arguments: [String]) throws {
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            guard argument.hasPrefix("--") else {
                words.append(argument)
                continue
            }
            let name = String(argument.dropFirst(2))
            if Self.flags.contains(name) {
                values[name] = ""
            } else if Self.options.contains(name), let value = remaining.popFirst(), !value.hasPrefix("--") {
                values[name] = value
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
