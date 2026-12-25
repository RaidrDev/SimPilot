import Foundation

/// Seeing and driving the screen, and the flows made out of it.
extension AgentCLI {
    static let screenCommands: Set<String> = ["look", "tap", "type", "submit", "scroll", "swipe", "wait", "expect", "logs"]

    private var sessions: SessionStore { SessionStore(registry: claims.registry) }
    private var service: SimulatorService { claims.service }

    private func driver() throws -> UIDriver {
        guard let ui else { throw UIError(message: "This build cannot read the screen.") }
        var driver = UIDriver(ui: ui)
        driver.pause = pause
        return driver
    }

    /// Answers with plain lines: they cost an agent far fewer tokens than JSON.
    func screenCommand(_ command: String, _ arguments: CLIArguments, on device: SimDevice) async throws -> String {
        do {
            return try await perform(command, arguments, on: device)
        } catch let error as ScreenError {
            // The error shows the screen, so `@n` now refers to it.
            var session = sessions.load(device.udid)
            session.seen = error.elements
            try sessions.save(session, for: device.udid)
            // What is missing may be the whole app.
            try await checkAlive(session, on: device)
            throw error
        }
    }

    private func perform(_ command: String, _ arguments: CLIArguments, on device: SimDevice) async throws -> String {
        var session = sessions.load(device.udid)
        if command == "logs" { return try await logs(of: session, arguments, on: device) }
        let driver = try driver()
        let output: [String]
        var step: [String]?

        switch command {
        case "look":
            let screen = try await driver.settled(device)
            let elements = screen.elements
            let match = arguments["match"]
            output = UIDriver.rows(elements).filter { row in
                match.map { row.localizedCaseInsensitiveContains($0) } ?? true
            }
            session.seen = elements
            // Otherwise the home screen would be read as if it were the app.
            try await checkAlive(session, on: device, inFront: screen.app)
        case "expect":
            let target = try arguments.required(1, "what should be there")
            let gone = arguments.flag("gone")
            let value = arguments["value"]
            let state = arguments.flag("disabled") ? "--disabled" : arguments.flag("enabled") ? "--enabled" : nil
            let partial = arguments.flag("partial")
            let elements = try await driver.wait(
                for: target, gone: gone, value: value, enabled: state.map { $0 == "--enabled" },
                match: partial ? .partial : .exact, seen: session.seen, on: device, seconds: 5)
            // A dead app shows none of what it should not.
            try await checkAlive(session, on: device)
            output = ["ok"]
            session.seen = elements
            step = ["expect", target] + (gone ? ["--gone"] : []) + (value.map { ["--value", $0] } ?? [])
                + (state.map { [$0] } ?? []) + (partial ? ["--partial"] : [])
        case "wait":
            let target = try arguments.required(1, "what to wait for")
            guard let seconds = Double(arguments["timeout"] ?? "10"), (0...120).contains(seconds) else {
                throw UsageError(message: "--timeout takes seconds, from 0 to 120.")
            }
            let gone = arguments.flag("gone")
            let partial = arguments.flag("partial")
            let elements = try await driver.wait(
                for: target, gone: gone, match: partial ? .partial : .exact, seen: session.seen,
                on: device, seconds: seconds)
            try await checkAlive(session, on: device)
            output = UIDriver.changes(from: session.seen, to: elements)
            session.seen = elements
            step = ["wait", target] + (gone ? ["--gone"] : []) + (partial ? ["--partial"] : [])
        default:
            let before: UIScreen
            switch command {
            case "tap":
                let target = try arguments.required(1, "what to tap")
                if arguments.flag("if-present") {
                    do {
                        _ = try await driver.wait(
                            for: target, gone: false, match: .acting, seen: session.seen, on: device, seconds: 2)
                    } catch is ScreenError {
                        // Not there because the dialog never came, or because the app is gone?
                        try await checkAlive(session, on: device)
                        session.steps.append(["tap", target, "--if-present"])
                        try sessions.save(session, for: device.udid)
                        return "(not there: \(target))"
                    }
                }
                let found: Int
                (before, found) = try await driver.find(target, on: device, seen: session.seen)
                let element = before.elements[found]
                guard element.enabled else { throw UIError(message: "\(element.description) can't be tapped.") }
                step = ["tap", Self.selector(found, in: before.elements)]
                    + (arguments.flag("if-present") ? ["--if-present"] : [])
                try before.press(found)
            case "type":
                let target = try arguments.required(1, "the field")
                let text = try arguments.required(2, "the text")
                let found: Int
                (before, found) = try await driver.find(target, on: device, seen: session.seen)
                let field = before.elements[found]
                guard field.kind == .field else {
                    throw UIError(message: "\(field.description) is not a text field, so nothing was typed.")
                }
                guard field.enabled else { throw UIError(message: "\(field.description) can't be typed in.") }
                let selector = Self.selector(found, in: before.elements)
                let recorded = field.secure == true ? "${\(FlowFile.secretName(for: selector))}" : text
                let submit = arguments.flag("submit") ? ["--submit"] : []
                // Words that start with dashes only survive after `--`, which ends the options.
                step = [selector, recorded].contains { $0.hasPrefix("--") }
                    ? ["type"] + submit + ["--", selector, recorded]
                    : ["type", selector, recorded] + submit
                try before.setText(text, at: found)
                if arguments.flag("submit") {
                    // The keyboard takes a moment to come up.
                    _ = try await driver.settled(device)
                    try await driver.ui.screen(of: device).submit()
                }
            case "swipe":
                // Named after the finger; scrolling is named after where the content goes.
                let fingers: [String: ScrollDirection] = ["left": .right, "right": .left, "up": .down, "down": .up]
                let name = try arguments.required(1, "up, down, left or right")
                guard let direction = fingers[name] else { throw UsageError(message: "Swipe up, down, left or right.") }
                let found: Int
                (before, found) = try await driver.find(
                    try arguments.required(2, "what to swipe"), on: device, seen: session.seen)
                step = ["swipe", name, Self.selector(found, in: before.elements)]
                try before.scroll(direction, at: found)
            case "submit":
                before = try await driver.ui.screen(of: device)
                step = ["submit"]
                try before.submit()
            default:
                let name = try arguments.required(1, "up, down, left or right")
                guard let direction = ScrollDirection(rawValue: name) else {
                    throw UsageError(message: "Scroll up, down, left or right.")
                }
                var index: Int?
                if let target = arguments["in"] {
                    let found = try await driver.find(target, on: device, seen: session.seen)
                    (before, index) = (found.0, found.1)
                } else {
                    before = try await driver.ui.screen(of: device)
                }
                try before.scroll(direction, at: index)
                step = ["scroll", name] + (index.map { ["--in", Self.selector($0, in: before.elements)] } ?? [])
            }
            try await pause(.milliseconds(100))
            let after = try await driver.settled(device)
            try await checkAlive(session, on: device, inFront: after.app)
            output = UIDriver.changes(from: before.elements, to: after.elements)
                + Self.mistyped(command, arguments, before: before.elements, after: after.elements)
            session.seen = after.elements
        }
        if let step { session.steps.append(step) }
        try sessions.save(session, for: device.udid)
        return output.joined(separator: "\n")
    }

    /// A field may reformat or refuse what is typed; say so rather than let it pass for typed.
    private static func mistyped(
        _ command: String, _ arguments: CLIArguments, before: [UIElement], after: [UIElement]
    ) -> [String] {
        guard command == "type", !arguments.flag("submit"), let target = arguments.word(1),
              let text = arguments.word(2),
              let was = try? UIDriver.resolve(target, in: before, seen: before, match: .acting),
              before[was].secure != true,
              let now = try? UIDriver.resolve("@\(was + 1)", in: after, seen: before),
              after[now].value != text
        else { return [] }
        return ["warning: the field holds “\(after[now].value)”, not what was typed"]
    }

    /// The steadiest way to name an element again: its identifier, else its label.
    static func selector(_ index: Int, in elements: [UIElement]) -> String {
        let element = elements[index]
        let identified = "#" + element.identifier
        if !element.identifier.isEmpty, (try? UIDriver.resolve(identified, in: elements, seen: [])) == index {
            return identified
        }
        if !element.label.isEmpty, (try? UIDriver.resolve(element.label, in: elements, seen: [])) == index {
            return element.label
        }
        return "@\(index + 1)"
    }

    /// Starts a new session on the app, and returns its first screen when it can be read.
    func opened(_ bundle: String, on device: SimDevice, step: [String]) async throws -> String {
        var session = Session(app: bundle, process: try await processName(of: bundle, on: device))
        session.steps = [step]
        guard let ui else {
            try sessions.save(session, for: device.udid)
            return "launched \(bundle)"
        }
        var driver = UIDriver(ui: ui)
        driver.pause = pause
        let screen: String
        do {
            try await pause(.milliseconds(800))
            let first = try await driver.settled(device)
            session.seen = first.elements
            screen = UIDriver.rows(session.seen).joined(separator: "\n")
        } catch let error as UIError {
            // The app did start; only reading it failed.
            screen = "(screen not readable: \(error.message))"
        }
        try sessions.save(session, for: device.udid)
        try await checkAlive(session, on: device)
        return "launched \(bundle)\n\(screen)"
    }

    /// The app was closed on purpose. Closing another one says nothing about the one being driven.
    func closed(_ bundle: String, on device: SimDevice) throws {
        var session = sessions.load(device.udid)
        guard session.app == bundle else { return }
        session.app = nil
        try sessions.save(session, for: device.udid)
    }

    func record(_ step: [String], on device: SimDevice) throws {
        var session = sessions.load(device.udid)
        session.steps.append(step)
        try sessions.save(session, for: device.udid)
    }

    private func processName(of bundle: String, on device: SimDevice) async throws -> String {
        let fallback = bundle.components(separatedBy: ".").last ?? bundle
        guard let data = try? await service.simctl.run(["get_app_container", device.udid, bundle, "app"]) else {
            return fallback
        }
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let info = NSDictionary(contentsOfFile: path + "/Info.plist")
        return info?["CFBundleExecutable"] as? String ?? fallback
    }

    /// Fails with the reason when the app being driven is no longer running.
    private func checkAlive(_ session: Session, on device: SimDevice, inFront: String = "") async throws {
        // Seen on screen is alive enough: asking launchd costs far more.
        guard let app = session.app, app != inFront else { return }
        let list = try await service.simctl.run(["spawn", device.udid, "launchctl", "list"])
        let running = String(decoding: list, as: UTF8.self).split(separator: "\n").contains {
            // A dead job can linger with `-` where the process number goes.
            $0.first?.isNumber == true && $0.contains("UIKitApplication:\(app)[")
        }
        guard !running else { return }
        var lines: [String] = []
        for attempt in 0..<3 where lines.isEmpty {
            if attempt > 0 { try await pause(.seconds(1)) }
            lines = try await logLines(of: session.process ?? "", last: "1m", match: nil, on: device)
        }
        // Earlier crashes are in the log too: only the last process's lines are about this one.
        if let last = lines.last, let range = last.range(of: "\\[[0-9]+:", options: .regularExpression) {
            lines = lines.filter { $0.contains(last[range]) }
        }
        throw UIError(message: (["\(app) is not running any more: it crashed or was closed. "
            + "Crash reports: ~/Library/Logs/DiagnosticReports/\(session.process ?? "")-*.ips"]
            + lines.suffix(8)).joined(separator: "\n"))
    }

    private func logs(of session: Session, _ arguments: CLIArguments, on device: SimDevice) async throws -> String {
        guard let process = session.process else {
            throw UIError(message: "Launch an app with `simpilot launch` first.")
        }
        let last = arguments["last"] ?? "2m"
        guard last.range(of: "^[0-9]+[smh]$", options: .regularExpression) != nil else {
            throw UsageError(message: "--last takes a time such as 30s, 5m or 1h.")
        }
        let lines = try await logLines(of: process, last: last, match: arguments["match"], on: device)
        return lines.isEmpty ? "(no log messages)" : lines.suffix(60).joined(separator: "\n")
    }

    /// What the app itself logged, without the system frameworks' chatter.
    private func logLines(of process: String, last: String, match: String?, on device: SimDevice) async throws -> [String] {
        let name = process.filter { $0 != "\"" && $0 != "\\" }
        let predicate = "process == \"\(name)\" AND (senderImagePath CONTAINS \"/\(name).app/\" "
            + "OR eventMessage CONTAINS[c] \"fatal error\" OR eventMessage CONTAINS \"uncaught exception\")"
        let data = try await service.simctl.run(
            ["spawn", device.udid, "log", "show", "--last", last, "--style", "compact", "--predicate", predicate])
        return String(decoding: data, as: UTF8.self).split(separator: "\n")
            .filter { $0.first?.isNumber == true }
            .filter { line in match.map { line.localizedCaseInsensitiveContains($0) } ?? true }
            // Drops the date; keeps the time and the message.
            .map { String($0.dropFirst(11).prefix(300)) }
    }

    // MARK: Flows

    /// Several commands in one call, answering with what changed from the first to the last.
    func runSteps(_ arguments: CLIArguments, on device: SimDevice) async throws -> FlowOutcome {
        var lines: [String] = []
        var index = 1
        while let line = arguments.word(index) {
            lines.append(line)
            index += 1
        }
        let steps = try FlowFile.steps(lines.joined(separator: "\n"))
        guard !steps.isEmpty else { throw UsageError(message: "Give the steps: do 'tap Add' 'tap Save'.") }
        let before = sessions.load(device.udid).seen
        for (position, step) in steps.enumerated() {
            let output = try await runStep(step, arguments, on: device)
            guard output.status == 0 else {
                return FlowOutcome(text: "stopped at step \(position + 1) of \(steps.count): "
                    + "\(FlowFile.line(step.words))\n\(output.message)", passed: false)
            }
        }
        let after = sessions.load(device.udid).seen
        return FlowOutcome(
            text: (["done: \(steps.count) steps"] + UIDriver.changes(from: before, to: after)).joined(separator: "\n"),
            passed: true)
    }

    private func runStep(
        _ step: (number: Int, words: [String]), _ arguments: CLIArguments, on device: SimDevice, language: String? = nil
    ) async throws -> Output {
        var words = step.words
        // Which simulator, and whether to overrule its owner, is for whoever runs the steps to say.
        let options = words.prefix { $0 != "--" }
        if let banned = options.first(where: { $0 == "--force" || $0 == "--device" }) {
            throw UsageError(message: "“\(banned)” can't be part of a step (line \(step.number)).")
        }
        // The command goes first, so that no option hides which one it is.
        if words.first?.hasPrefix("-") == true {
            throw UsageError(message: "A step starts with its command (line \(step.number)).")
        }
        switch words.first {
        case "expect-gone": words.replaceSubrange(0...0, with: ["expect", "--gone"])
        case "launch", "relaunch":
            if let language {
                if let at = words.firstIndex(of: "--lang"), words.indices.contains(at + 1) {
                    words[at + 1] = language
                } else {
                    words += ["--lang", language]
                }
                words[0] = "relaunch"
            }
        case "claim", "release", "gc", "run", "save", "shots", "uninstall", "up", "do":
            throw UsageError(message: "“\(words[0])” can't be one of several steps (line \(step.number)).")
        default: break
        }
        if words.first == "type", let at = words.indices.last(where: { FlowFile.secret(in: words[$0]) != nil }),
           let name = FlowFile.secret(in: words[at]) {
            guard let value = environment[name] else {
                throw UsageError(message: "Set \(name) to what line \(step.number) types in the password field.")
            }
            words[at] = value
            // A password may start with dashes.
            if value.hasPrefix("--"), !words.contains("--") {
                let flags = words.filter { $0 == "--submit" }
                words = ["type"] + flags + ["--"] + words.dropFirst().filter { $0 != "--submit" }
            }
        }
        // Ahead of any `--`, after which everything is plain text.
        words.insert(
            contentsOf: ["--device", device.udid] + (arguments.flag("force") ? ["--force"] : []), at: min(1, words.count))
        return await run(words)
    }

    func saveFlow(_ arguments: CLIArguments, on device: SimDevice) throws -> [String: Any] {
        let file = url(try arguments.required(1, "the flow file to write"))
        let steps = sessions.load(device.udid).steps
        guard !steps.isEmpty else { throw UIError(message: "Nothing to save: `launch` an app and drive it first.") }
        let text = "# SimPilot flow. On your own simulator: simpilot claim, simpilot install <App.app>,\n"
            + "# then simpilot run \(file.lastPathComponent). `expect` lines are what it checks.\n"
            + (steps.contains { $0.contains { FlowFile.secret(in: $0) != nil } }
                ? "# Passwords are not saved: set the ${\(FlowFile.secretPrefix)…} variables below.\n" : "")
            + steps.map(FlowFile.line).joined(separator: "\n") + "\n"
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        var result: [String: Any] = ["file": file.path, "steps": steps.count]
        let numbered = steps.filter { $0.contains { $0.hasPrefix("@") && Int($0.dropFirst()) != nil } }
        if !numbered.isEmpty {
            result["warning"] = "These steps point at elements by position, which breaks easily: "
                + numbered.map(FlowFile.line).joined(separator: "; ")
        }
        return result
    }

    private static func newFolder(_ name: String, in parent: URL) throws -> URL {
        for number in 1...10_000 {
            let folder = parent.appendingPathComponent("\(name)-\(number)")
            if mkdir(folder.path, 0o755) == 0 { return folder }
            guard errno == EEXIST else { break }
        }
        throw UIError(message: "Could not create a folder in \(parent.path).")
    }

    /// Runs each line as a command, stopping at the first that fails.
    func runFlow(_ arguments: CLIArguments, on device: SimDevice) async throws -> FlowOutcome {
        let file = url(try arguments.required(1, "a flow file"))
        let steps = try FlowFile.steps(String(contentsOf: file, encoding: .utf8))
        guard !steps.isEmpty else { throw UsageError(message: "\(file.lastPathComponent) has no steps.") }
        let language = arguments["lang"]
        let report = arguments["report"].map(url)
        if let report { try FileManager.default.createDirectory(at: report, withIntermediateDirectories: true) }

        var rows: [String] = []
        var failure: String?
        // A flow may come from anyone: what it writes goes to a new folder of the report, under a
        // plain name, so it can't replace a file.
        var shots: URL?
        func screenshotTarget(_ step: (number: Int, words: [String])) throws -> (number: Int, words: [String]) {
            guard step.words.first == "screenshot" else { return step }
            let name = step.words.count == 2 ? step.words[1] : ""
            guard let report, !name.hasPrefix("."), !name.hasPrefix("-"), !name.contains("/"),
                  name.lowercased().hasSuffix(".png")
            else {
                throw UsageError(message: "A flow's screenshot takes a plain file name ending in .png, saved "
                    + "in the report: run with --report (line \(step.number)).")
            }
            if shots == nil { shots = try Self.newFolder("screenshots", in: report) }
            let file = shots!.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: file.path) else {
                throw UsageError(message: "“\(name)” is used twice (line \(step.number)).")
            }
            return (step.number, ["screenshot", file.path])
        }
        for (position, step) in steps.enumerated() {
            let output = try await runStep(try screenshotTarget(step), arguments, on: device, language: language)
            var row = "\(position + 1). \(output.status == 0 ? "✅" : "❌") `\(FlowFile.line(step.words))`"
            if let report {
                let image = "step-\(position + 1).png"
                if (try? await service.screenshot(of: device.udid, to: report.appendingPathComponent(image))) != nil {
                    row += "\n\n   <img src=\"\(image)\" width=\"220\">\n"
                }
            }
            if output.status != 0 {
                row += "\n\n```\n\(output.message)\n```"
                failure = "failed at line \(step.number): \(FlowFile.line(step.words))\n\(output.message)"

                rows.append(row)
                break
            }
            rows.append(row)
        }
        var lines = ["\(failure == nil ? "passed" : "stopped"): \(rows.count) of \(steps.count) steps"]
        if let failure { lines.append(failure) }
        if let report {
            let title = "# \(file.lastPathComponent): \(failure == nil ? "passed" : "failed")"
            let header = "\(title)\n\n\(device.name), \(device.runtimeName)" + (language.map { ", \($0)" } ?? "")
            let markdown = report.appendingPathComponent("report.md")
            try (header + "\n\n" + rows.joined(separator: "\n") + "\n")
                .write(to: markdown, atomically: true, encoding: .utf8)
            lines.append("report: \(markdown.path)")
        }
        return FlowOutcome(text: lines.joined(separator: "\n"), passed: failure == nil)
    }
}
