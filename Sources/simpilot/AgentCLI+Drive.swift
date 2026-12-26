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
        var warnings: [String] = []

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
            step = Self.stepWords("expect", [target], (gone ? ["--gone"] : []) + (value.map { Self.option("value", $0) } ?? [])
                + (state.map { [$0] } ?? []) + (partial ? ["--partial"] : []))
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
            step = Self.stepWords("wait", [target], (gone ? ["--gone"] : []) + (partial ? ["--partial"] : []))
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
                        session.steps.append(Self.stepWords("tap", [target], ["--if-present"]))
                        try sessions.save(session, for: device.udid)
                        return "(not there: \(target))"
                    }
                }
                let found: Int
                (before, found) = try await driver.find(target, on: device, seen: session.seen)
                let element = before.elements[found]
                guard element.enabled else { throw UIError(message: "\(element.description) can't be tapped.") }
                step = Self.stepWords("tap", [Self.selector(found, in: before.elements)],
                                      (arguments.flag("if-present") ? ["--if-present"] : [])
                                          + (arguments.flag("anyway") ? ["--anyway"] : []))
                try before.press(found, anyway: arguments.flag("anyway"))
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
                // A flow could aim a password at any field, where it would be there for all to read.
                guard secret == nil || field.secure == true else {
                    throw UIError(message: "\(field.description) is not a password field, so the password "
                        + "was not typed.")
                }
                let recorded = secret == nil && field.secure == true
                    ? "${\(FlowFile.secretName(for: selector, after: session.steps))}" : text
                step = Self.stepWords("type", [selector, recorded],
                                      ["submit", "anyway", "allow-rewrite"].filter(arguments.flag).map { "--" + $0 })
                do {
                    let warning = try before.setText(
                        secret ?? text, at: found, anyway: arguments.flag("anyway"),
                        rewrites: arguments.flag("allow-rewrite"))
                    warnings += [warning].compactMap { $0 }
                } catch {
                    // A field may be missing because the whole app is.
                    try await checkAlive(session, on: device)
                    throw error
                }
                if arguments.flag("submit") {
                    // The keyboard takes a moment to come up.
                    _ = try await driver.settled(device)
                    // Return must not go to whatever took the keyboard: an alert, or the next
                    // screen of a field that leaves when filled, such as a code.
                    if try await !driver.ui.screen(of: device).submitTyped() {
                        warnings.append("warning: return was not pressed: the keyboard is no longer on "
                            + "the field typed in. `look` shows what is there now.")
                    }
                }
            case "swipe":
                // Named after the finger; scrolling is named after where the content goes.
                let fingers: [String: ScrollDirection] = ["left": .right, "right": .left, "up": .down, "down": .up]
                let name = try arguments.required(1, "up, down, left or right")
                guard let direction = fingers[name] else { throw UsageError(message: "Swipe up, down, left or right.") }
                let found: Int
                (before, found) = try await driver.find(
                    try arguments.required(2, "what to swipe"), on: device, seen: session.seen)
                step = Self.stepWords("swipe", [name, Self.selector(found, in: before.elements)])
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
                step = ["scroll", name] + (index.map {
                    Self.option("in", Self.selector($0, in: before.elements))
                } ?? [])
            }
            try await pause(.milliseconds(100))
            let after = try await driver.settled(device)
            try await checkAlive(session, on: device, inFront: after.app)
            output = UIDriver.changes(from: before.elements, to: after.elements) + warnings
            session.seen = after.elements
        }
        if let step { session.steps.append(step) }
        try sessions.save(session, for: device.udid)
        return output.joined(separator: "\n")
    }

    /// A step as `run` will read it: words that start with dashes only survive after `--`.
    static func stepWords(_ command: String, _ words: [String], _ options: [String] = []) -> [String] {
        words.contains { $0.hasPrefix("--") } ? [command] + options + ["--"] + words : [command] + words + options
    }

    /// An option and its value, in one word when the value would pass for another option.
    static func option(_ name: String, _ value: String) -> [String] {
        value.hasPrefix("--") ? ["--\(name)=\(value)"] : ["--\(name)", value]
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
        try check(steps, fromFile: false)
        let before = sessions.load(device.udid).seen
        var warnings: [String] = []
        for (position, step) in steps.enumerated() {
            let output = try await runStep(step, arguments, on: device)
            guard output.status == 0 else {
                return FlowOutcome(text: (["stopped at step \(position + 1) of \(steps.count): "
                    + "\(FlowFile.line(step.words))", output.message] + warnings).joined(separator: "\n"), passed: false)
            }
            warnings += Self.warnings(in: output, step: position + 1)
        }
        let after = sessions.load(device.udid).seen
        return FlowOutcome(
            text: (["done: \(steps.count) steps"] + UIDriver.changes(from: before, to: after) + warnings)
                .joined(separator: "\n"),
            passed: true)
    }

    /// What a step passed with but said to watch out for.
    private static func warnings(in output: Output, step: Int) -> [String] {
        output.text.split(separator: "\n").filter { $0.hasPrefix("warning: ") }.map { "\($0) (step \(step))" }
    }

    /// Everything that can be refused is, before the first step runs: stopping halfway leaves
    /// the app half driven.
    private func check(_ steps: [(number: Int, words: [String])], fromFile: Bool) throws {
        var missing: [String] = []
        for step in steps {
            // The command goes first, so that no option hides which one it is.
            guard let command = step.words.first, !command.hasPrefix("-") else {
                throw UsageError(message: "A step starts with its command (line \(step.number)).")
            }
            // Which simulator, and whether to overrule its owner, is for whoever runs the steps to say.
            // Asked of the parsed words, so that no spelling (`--device=X`) gets past.
            let parsed = try CLIArguments(step.words)
            if let banned = parsed.flag("force") ? "--force" : parsed["device"] != nil ? "--device" : nil {
                throw UsageError(message: "“\(banned)” can't be part of a step (line \(step.number)).")
            }
            if ["claim", "release", "gc", "run", "save", "shots", "uninstall", "up", "do"].contains(command) {
                throw UsageError(message: "“\(command)” can't be one of several steps (line \(step.number)).")
            }
            // In a flow, a plain name: whatever it says, it ends up in a new folder of the report.
            if command == "screenshot", fromFile {
                guard step.words.count == 2, !step.words[1].hasPrefix("."), !step.words[1].contains("/") else {
                    throw UsageError(message: "A flow's screenshot takes a plain file name, without folders "
                        + "(line \(step.number)).")
                }
            }
            if let name = secretName(of: step.words), environment[name] == nil, !missing.contains(name) {
                missing.append(name)
            }
        }
        if !missing.isEmpty {
            throw UsageError(message: "Set \(missing.joined(separator: ", ")) to what is typed in the password "
                + "fields: passwords are not saved in flows.")
        }
    }

    /// The variable a `type` step takes its text from.
    private func secretName(of words: [String]) -> String? {
        guard words.first == "type", let text = (try? CLIArguments(words))?.word(2) else { return nil }
        return FlowFile.secret(in: text)
    }

    private func runStep(
        _ step: (number: Int, words: [String]), _ arguments: CLIArguments, on device: SimDevice, language: String? = nil
    ) async throws -> Output {
        var words = step.words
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
        default: break
        }
        var command = self
        command.secret = secretName(of: words).flatMap { environment[$0] }
        // Ahead of any `--`, after which everything is plain text.
        words.insert(
            contentsOf: ["--device", device.udid] + (arguments.flag("force") ? ["--force"] : []), at: min(1, words.count))
        return await command.run(words)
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

    /// `name` as a PNG's file name that `taken` doesn't hold yet.
    static func pngName(_ name: String, taken: (String) -> Bool) -> String {
        let plain = String(name.drop { $0 == "." || $0 == "-" })
        let stem = (plain as NSString).deletingPathExtension
        let base = stem.isEmpty ? "screenshot" : stem
        var result = base + ".png", number = 2
        while taken(result) {
            result = "\(base)-\(number).png"
            number += 1
        }
        return result
    }

    /// In a flow a screenshot is only a name, saved in the report: one of its own, so none is lost.
    func recordScreenshot(_ name: String, on device: SimDevice) throws {
        let used = Set(sessions.load(device.udid).steps.filter { $0.first == "screenshot" }
            .compactMap { $0.last?.lowercased() })
        try record(["screenshot", Self.pngName(name) { used.contains($0.lowercased()) }], on: device)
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
        let text = try String(contentsOf: file, encoding: .utf8)
        let language = arguments["lang"]
        let report = arguments["report"].map(url)
        if let report { try FileManager.default.createDirectory(at: report, withIntermediateDirectories: true) }

        // Before anything runs, and leaving no earlier verdict behind in the report.
        let steps: [(number: Int, words: [String])]
        do {
            steps = try FlowFile.steps(text)
            guard !steps.isEmpty else { throw UsageError(message: "\(file.lastPathComponent) has no steps.") }
            try check(steps, fromFile: true)
        } catch {
            if let report {
                try "# \(file.lastPathComponent): failed\n\nNothing was run. \(error.localizedDescription)\n"
                    .write(to: report.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
            }
            throw error
        }

        var rows: [String] = []
        var failure: String?
        var warned: [String] = []
        var skipped = 0
        // Screenshots go to a new folder of the report, so a flow can't replace a file.
        var shots: URL?
        for (position, step) in steps.enumerated() {
            var words = step.words
            if words.first == "screenshot" {
                guard let report else {
                    try recordScreenshot(words[1], on: device)
                    skipped += 1
                    rows.append("\(position + 1). ⏭ `\(FlowFile.line(words))`")
                    continue
                }
                if shots == nil { shots = try Self.newFolder("screenshots", in: report) }
                let folder = shots!
                words[1] = folder.appendingPathComponent(Self.pngName(words[1]) {
                    FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
                }).path
            }
            let output = try await runStep((step.number, words), arguments, on: device, language: language)
            var row = "\(position + 1). \(output.status == 0 ? "✅" : "❌") `\(FlowFile.line(step.words))`"
            if let report {
                let image = "step-\(position + 1).png"
                if (try? await service.screenshot(of: device.udid, to: report.appendingPathComponent(image))) != nil {
                    row += "\n\n   <img src=\"\(image)\" width=\"220\">\n"
                }
            }
            let warnings = Self.warnings(in: output, step: position + 1)
            warned += warnings
            for warning in warnings { row += "\n\n   ⚠️ \(warning)" }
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
        lines += warned
        if skipped > 0 { lines.append("\(skipped) screenshot(s) skipped: run with --report to keep them.") }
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
