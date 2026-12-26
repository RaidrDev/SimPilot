import XCTest
@testable import simpilot

final class SharedSpotTests: XCTestCase {
    /// A button at (200, 200), 100×20, and whatever else is given.
    private func screen(_ others: String, button: String = "") throws -> RunnerScreen {
        try RunnerScreen(answer: Data("""
        {"elements":[{"kind":"button","label":"Buy","node":5,"x":200,"y":200,"width":100,"height":20\(button)},
        \(others)]}
        """.utf8), runner: RunnerEndpoint(port: 1, token: "t"))
    }

    private func sharing(_ screen: RunnerScreen) throws -> String? {
        screen.sharing(0, at: try screen.touchPoint(0))?.label
    }

    func testWhatLiesOnTheSpotStopsTheTap() throws {
        // A banner's words, and a bigger button drawn over this one: listed in either order.
        for other in [#"{"kind":"text","label":"Offline","x":200,"y":198,"width":90,"height":20}"#,
                      #"{"kind":"button","label":"Top","x":200,"y":190,"width":300,"height":60}"#] {
            let screen = try screen(other)
            XCTAssertNotNil(try sharing(screen), other)
            // Refused before anything is sent: no runner listens on that port.
            XCTAssertThrowsError(try screen.press(0, anyway: false)) {
                XCTAssertTrue($0.localizedDescription.contains("--anyway"), $0.localizedDescription)
            }
            XCTAssertThrowsError(try screen.press(0, anyway: true)) {
                XCTAssertTrue($0.localizedDescription.contains("stopped answering"), $0.localizedDescription)
            }
        }
    }

    func testWhatCannotBeInTheWayDoesNot() throws {
        for other in [
            #"{"kind":"text","label":"Away","x":200,"y":300,"width":90,"height":20}"#,
            #"{"kind":"other","label":"Container","x":200,"y":200,"width":400,"height":800}"#,
            #"{"kind":"image","label":"Backdrop","x":200,"y":200,"width":400,"height":800}"#,
            #"{"kind":"button","label":"Part","node":6,"within":[5],"x":200,"y":200,"width":20,"height":20}"#,
            #"{"kind":"button","label":"Whole","node":2,"x":200,"y":200,"width":300,"height":60}"#,
        ] {
            let whole = other.contains("Whole")
            XCTAssertNil(try sharing(screen(other, button: whole ? #","within":[2]"# : "")), other)
        }
        // A bar is drawn over what scrolls under it, not the other way round.
        let row = #"{"kind":"button","label":"Row","x":200,"y":200,"width":400,"height":44}"#
        XCTAssertNil(try sharing(screen(row, button: #","bar":true"#)))
        let bar = #"{"kind":"button","label":"Tab","bar":true,"x":200,"y":200,"width":80,"height":50}"#
        XCTAssertEqual(try sharing(screen(bar)), "Tab")
    }

    /// Whether tapping (or typing in) the first element is refused because of the second.
    private func refused(_ target: String, _ other: String) throws -> Bool {
        let screen = try RunnerScreen(answer: Data(#"{"screen":[402,874],"elements":[\#(target),\#(other)]}"#.utf8),
                                      runner: RunnerEndpoint(port: 1, token: "t"))
        return screen.sharing(0, at: try screen.touchPoint(0)) != nil
    }

    private func element(_ kind: String, _ x: Int, _ y: Int, _ width: Int, _ height: Int, _ more: String = "") -> String {
        #"{"kind":"\#(kind)","label":"e","x":\#(x),"y":\#(y),"width":\#(width),"height":\#(height)\#(more)}"#
    }

    func testWhatFloatsOverAListOrAPageCanBeTapped() throws {
        let row = element("button", 200, 790, 370, 52, #","node":9,"panes":[3],"pane":[0,0,402,874]"#)
        let floating = element("button", 355, 794, 61, 59, #","node":20"#)
        let under = element("button", 355, 790, 370, 52, #","node":9,"panes":[3],"pane":[0,0,402,874]"#)
        XCTAssertFalse(try refused(floating, under))
        XCTAssertTrue(try refused(row.replacingOccurrences(of: #""x":200"#, with: #""x":355"#), floating))
    }

    func testAPanelOrDropdownWithAListIsNotTakenForThePage() throws {
        let button = element("button", 201, 700, 200, 44, #","node":5"#)
        for pane in ["[0,437,402,437]", "[16,600,370,200]", "[0,0,300,874]", "[0,200,402,674]"] {
            let row = element("button", 201, 700, 370, 52, #","node":9,"panes":[3],"pane":\#(pane)"#)
            XCTAssertTrue(try refused(button, row), pane)
        }
        let page = element("button", 201, 700, 370, 52, #","node":9,"panes":[3],"pane":[0,0,402,874]"#)
        XCTAssertFalse(try refused(button, page))
    }

    func testAFieldGoneBeforeTypingFailsTheStep() throws {
        let listener = try FakeListener { _ in ["vanished": true] }
        let screen = try RunnerScreen(
            answer: Data(#"{"elements":[{"kind":"field","label":"Search","x":200,"y":200,"width":300,"height":30}]}"#.utf8),
            runner: RunnerEndpoint(port: listener.port, token: "t"))
        XCTAssertThrowsError(try screen.setText("new", at: 0, anyway: false, rewrites: false)) {
            XCTAssertTrue($0.localizedDescription.contains("nothing was typed"), $0.localizedDescription)
        }
        withExtendedLifetime(listener) {}
    }

    func testASheetIsOverThePageBehindIt() throws {
        let sheet = element("button", 200, 557, 355, 50, #","node":40,"panes":[30],"pane":[8,415,386,451]"#)
        let behind = element("button", 200, 541, 370, 52, #","node":9,"panes":[3],"pane":[0,0,402,874]"#)
        XCTAssertFalse(try refused(sheet, behind))
        XCTAssertTrue(try refused(behind, sheet))
        // Side by side in the same list, or one list within another, says nothing about order.
        let nested = element("button", 200, 541, 355, 50, #","node":40,"panes":[3,30],"pane":[8,415,386,451]"#)
        XCTAssertTrue(try refused(nested, behind))
    }

    func testLabelsAndAccessoriesAreNotCovers() throws {
        let button = element("button", 201, 380, 220, 60)
        XCTAssertFalse(try refused(button, element("text", 201, 380, 49, 20)), "a label in the middle")
        XCTAssertFalse(try refused(element("button", 201, 457, 112, 34), element("text", 201, 457, 186, 14)))
        XCTAssertTrue(try refused(button, element("text", 201, 362, 49, 40)), "words off the middle")
        XCTAssertTrue(try refused(button, element("text", 201, 380, 300, 90)), "a veil with a name")
        XCTAssertTrue(try refused(button, element("other", 201, 380, 300, 90, #","leaf":true"#)))
        XCTAssertFalse(try refused(button, element("other", 201, 380, 300, 90)), "a container")
        let clear = element("button", 341, 641, 77, 14), field = element("field", 201, 641, 370, 34)
        XCTAssertFalse(try refused(clear, field))
        XCTAssertTrue(try refused(field, element("button", 201, 641, 100, 20)), "a button on the field")
    }

    func testTheAppsToLeave() {
        let running = ["com.apple.Spotlight", "com.a", "com.b"]
        XCTAssertEqual(RunnerSimulatorUI.toLeave(running: running, closing: "com.b", last: "com.a"), ["com.b", "com.a"])
        XCTAssertEqual(RunnerSimulatorUI.toLeave(running: running, closing: "com.a", last: "com.a"), ["com.a"])
        XCTAssertEqual(RunnerSimulatorUI.toLeave(running: running, closing: "com.gone", last: nil), [])
        XCTAssertEqual(RunnerSimulatorUI.toLeave(running: running, closing: nil, last: nil), ["com.a", "com.b"])
    }

    func testAFieldThatHoldsSomethingElseIsSaid() {
        func held(_ value: String, _ typed: String) -> String? {
            let answer = try! JSONSerialization.data(withJSONObject: ["value": value, "placeholder": "Email"])
            return RunnerScreen.mistyped(answer, typed)
        }
        XCTAssertEqual(held("ana@x.com.ejemplo.com", "ana@x.com"), "ana@x.com.ejemplo.com")
        XCTAssertNil(held("ana@x.com", "ana@x.com"))
        XCTAssertNil(held("Email", ""), "an empty field shows its placeholder")
        XCTAssertNil(held("Email", "Email"))
        XCTAssertEqual(held("Email", "a"), "")
        XCTAssertNil(held("done", "done\n"))
        XCTAssertNil(RunnerScreen.mistyped(Data("{}".utf8), "secret"), "a password field says nothing")
    }
}

final class TypedSecretTests: XCTestCase {
    private let secret = "s3cret-\(UUID().uuidString)"

    /// Every file under `folder` that holds the secret.
    private func holding(_ folder: URL) -> [String] {
        (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).filter {
            FileManager.default.contents(atPath: folder.appendingPathComponent($0).path)?
                .range(of: Data(secret.utf8)) != nil
        }
    }

    func testTheRunnerKeepsItsResultsInThePrivateFolder() {
        let command = RunnerStore.command(
            testRun: URL(fileURLWithPath: "/p/r.xctestrun"), udid: "A", port: URL(fileURLWithPath: "/p/A.port"),
            derived: URL(fileURLWithPath: "/p/A.dd"), results: URL(fileURLWithPath: "/p/A.xcresult"))
        for (option, value) in [("-derivedDataPath", "/p/A.dd"), ("-resultBundlePath", "/p/A.xcresult")] {
            XCTAssertEqual(command.firstIndex(of: option).map { command[$0 + 1] }, value)
        }
    }

    func testNothingTypedIsLeftOnceTheRunnerEnds() async throws {
        let folder = try temporaryDirectory(for: self)
        let port = folder.appendingPathComponent("A.port"), log = folder.appendingPathComponent("A.log")
        let derived = folder.appendingPathComponent("A.dd"), results = folder.appendingPathComponent("A.xcresult")
        // Stands in for xcodebuild: it says something, serves, then writes down what was typed.
        let fake = #"echo starting; mkdir -p "$2" "$3"; echo 1 > "$1"; echo "Type '$4'"; "#
            + #"echo "$4" > "$2/a"; echo "$4" > "$3/b"; echo "Type '$4'" >&2"#
        let command = RunnerStore.quietAfterStart(
            ["/bin/sh", "-c", fake, "fake", port.path, derived.path, results.path, secret],
            port: port, leftovers: [derived, results])
        let process = try RunnerStore.detached(command, environment: [:], log: log)
        let status = try await RunnerStore.wait(for: process, seconds: 30)
        XCTAssertEqual(status, 0)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "starting\n")
        XCTAssertEqual(holding(folder), [])
    }

    func testStoppingDeletesTheResults() throws {
        let folder = try temporaryDirectory(for: self)
        for kind in ["dd", "xcresult"] {
            let results = folder.appendingPathComponent("A.\(kind)/Logs")
            try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
            try secret.write(to: results.appendingPathComponent("log"), atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(holding(folder).count, 2)
        RunnerStore(sources: nil, directory: folder).stop(on: "A")
        XCTAssertEqual(holding(folder), [])
    }
}

/// An app whose screen has one field and a button, and that may refuse to leave.
private final class StubbornApp: SimulatorUI, @unchecked Sendable {
    var staysInFront = false
    var stopped = false
    var onStop: @Sendable () -> Void = {}
    private(set) var anyway: [Bool] = []
    private(set) var rewrites: [Bool] = []
    private(set) var submitted = 0
    /// Whether filling the field takes the app somewhere else.
    var leavesWhenFilled = false
    var filled = false

    struct Screen: UIScreen {
        let app: StubbornApp
        var elements: [UIElement] {
            app.filled && app.leavesWhenFilled
                // The next screen has a field of its own, with the keyboard up.
                ? [UIElement(kind: .field, label: "Code"), UIElement(kind: .other, label: UIElement.keyboardShown)]
                : [UIElement(kind: .button, label: "Go"), UIElement(kind: .other, label: "--list"),
                   UIElement(kind: .field, label: "Code")]
        }
        func press(_ index: Int, anyway: Bool) throws { app.anyway.append(anyway) }
        func setText(_ text: String, at index: Int, anyway: Bool, rewrites: Bool) throws -> String? {
            app.rewrites.append(rewrites)
            app.filled = true
            return rewrites ? "warning: the field holds “X”, not what was typed" : nil
        }
        func scroll(_ direction: ScrollDirection, at index: Int?) throws {}
        func submit() throws { app.submitted += 1 }
        func submitTyped() throws -> Bool {
            if app.filled && app.leavesWhenFilled { return false }
            try submit()
            return true
        }
    }

    func prepare(_ device: SimDevice, closing: String?) async throws { if staysInFront { throw StillInFront() } }
    func screen(of device: SimDevice) async throws -> UIScreen { Screen(app: self) }
    func stop(udid: String) { stopped = true; onStop() }
}

final class ReleaseFindingsTests: XCTestCase {
    private let fake = FakeSimctl()
    private let app = StubbornApp()
    private var cli: AgentCLI!
    private var folder: URL!

    override func setUp() async throws {
        folder = try temporaryDirectory(for: self)
        fake.handler = { arguments in
            switch arguments.first {
            case "list": return deviceListJSON([("d", "Booted", true)])
            case "spawn": return Data("77\t0\tUIKitApplication:com.x[1]".utf8)
            case "io":
                try Data("png".utf8).write(to: URL(fileURLWithPath: arguments[4]))
                return Data()
            default: return Data()
            }
        }
        cli = AgentCLI(
            claims: ClaimService(
                service: SimulatorService(simctl: fake),
                registry: ClaimRegistry(file: folder.appendingPathComponent("claims.json"))),
            owner: "me", directory: folder)
        cli.ui = app
        cli.pause = { _ in }
        _ = await cli.run(["claim", "--device", "d"])
    }

    private func run(_ words: String...) async -> AgentCLI.Output { await cli.run(words) }

    func testAnAppThatStaysInFrontIsNotClosed() async {
        app.staysInFront = true
        for command in [["terminate", "--bundle", "com.x"], ["launch", "--bundle", "com.x"], ["install", "A.app"]] {
            let output = await cli.run(command)
            XCTAssertEqual(output.status, 1, output.text)
            XCTAssertTrue(output.message.contains("stayed in front"), output.message)
        }
        XCTAssertFalse(fake.commands.contains { ["terminate", "install", "launch"].contains($0.first) })
    }

    func testAnywayIsPassedOnAndSaved() async throws {
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("tap", "Go", "--anyway")
        XCTAssertEqual(app.anyway, [true])
        _ = await run("save", "a.flow")
        let text = try String(contentsOf: folder.appendingPathComponent("a.flow"), encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("tap Go --anyway\n"), text)
    }

    func testNoSpellingOfAStepChoosesASimulator() async throws {
        for step in ["tap Go --device=other", "tap Go --device other", "tap Go --force", "ui --device=other --appearance dark"] {
            for force in [[], ["--force"]] {
                let done = await cli.run(["do", "tap Go", step] + force)
                XCTAssertEqual(done.status, 64, done.text)
                try "tap Go\n\(step)\n".write(to: folder.appendingPathComponent("d.flow"), atomically: true, encoding: .utf8)
                let replay = await cli.run(["run", "d.flow"] + force)
                XCTAssertEqual(replay.status, 64, replay.text)
            }
        }
        XCTAssertEqual(app.anyway, [], "refused before the first step")
    }

    func testAnywayDoesNotAcceptAnotherText() async throws {
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("type", "Code", "a", "--anyway")
        _ = await run("type", "Code", "a", "--allow-rewrite")
        XCTAssertEqual(app.rewrites, [false, true])
        _ = await run("save", "w.flow")
        let text = try String(contentsOf: folder.appendingPathComponent("w.flow"), encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("type Code a --anyway\ntype Code a --allow-rewrite\n"), text)
    }

    func testDoAndTheReportKeepWarnings() async throws {
        _ = await run("launch", "--bundle", "com.x")
        let done = await run("do", "type Code a --allow-rewrite", "tap Go")
        XCTAssertTrue(done.text.contains("warning: the field holds “X”, not what was typed (step 1)"), done.text)
        try "type Code a --allow-rewrite\n".write(to: folder.appendingPathComponent("r.flow"), atomically: true, encoding: .utf8)
        let replay = await run("run", "r.flow", "--report", "out")
        XCTAssertTrue(replay.text.contains("warning: the field holds"), replay.text)
        let report = try String(contentsOf: folder.appendingPathComponent("out/report.md"), encoding: .utf8)
        XCTAssertTrue(report.contains("⚠️ warning: the field holds"), report)
    }

    func testAFieldThatLeftWhenFilledIsNotSubmitted() async throws {
        app.leavesWhenFilled = true
        _ = await run("launch", "--bundle", "com.x")
        let typed = await run("type", "Code", "123456", "--submit")
        XCTAssertEqual(typed.status, 0, typed.text)
        XCTAssertEqual(app.submitted, 0)
        XCTAssertTrue(typed.text.contains("warning: return was not pressed"), typed.text)
        _ = await run("save", "s.flow")
        let text = try String(contentsOf: folder.appendingPathComponent("s.flow"), encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("type Code 123456 --submit\n"), text)
    }

    func testReturnNotPressedIsSaidAndDoGoesOn() async {
        app.leavesWhenFilled = true
        _ = await run("launch", "--bundle", "com.x")
        let done = await run("do", "type Code 1 --submit", "expect Code")
        XCTAssertEqual(done.status, 0, done.text)
        XCTAssertTrue(done.text.contains("warning: return was not pressed"), done.text)
        XCTAssertTrue(done.text.contains("(step 1)"), done.text)
    }

    func testAFieldThatStaysIsSubmitted() async {
        _ = await run("launch", "--bundle", "com.x")
        let typed = await run("type", "Code", "123456", "--submit")
        XCTAssertEqual(app.submitted, 1)
        XCTAssertFalse(typed.text.contains("return was not pressed"), typed.text)
    }

    func testDoTakesAScreenshotPathAndAFlowDoesNot() async throws {
        let shot = folder.appendingPathComponent("s.png").path
        let done = await run("do", "screenshot \(shot)")
        XCTAssertEqual(done.status, 0, done.text)
        XCTAssertTrue(FileManager.default.fileExists(atPath: shot))
        try "screenshot \(shot)\n".write(to: folder.appendingPathComponent("s.flow"), atomically: true, encoding: .utf8)
        let replay = await run("run", "s.flow")
        XCTAssertEqual(replay.status, 64, replay.text)
    }

    func testABrokenFlowLeavesNoEarlierVerdict() async throws {
        let file = folder.appendingPathComponent("b.flow")
        let report = folder.appendingPathComponent("out/report.md")
        try "tap Go\n".write(to: file, atomically: true, encoding: .utf8)
        let first = await run("run", "b.flow", "--report", "out")
        XCTAssertEqual(first.status, 0, first.text)
        try "tap \"Go\n".write(to: file, atomically: true, encoding: .utf8)
        let broken = await run("run", "b.flow", "--report", "out")
        XCTAssertEqual(broken.status, 1, broken.text)
        let text = try String(contentsOf: report, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# b.flow: failed") && text.contains("Unfinished quote"), text)
    }

    func testAScrollInSomethingThatStartsWithDashesReplays() async throws {
        _ = await run("launch", "--bundle", "com.x")
        let scrolled = await run("scroll", "down", "--in=--list")
        XCTAssertEqual(scrolled.status, 0, scrolled.text)
        _ = await run("save", "c.flow")
        let text = try String(contentsOf: folder.appendingPathComponent("c.flow"), encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("scroll down --in=--list\n"), text)
        let replay = await run("run", "c.flow")
        XCTAssertEqual(replay.status, 0, replay.text)
    }

    func testTheRunnerStopsBeforeItsSimulatorIsShutDown() async throws {
        let registry = ClaimRegistry(file: folder.appendingPathComponent("t.json"))
        let simctl = FakeSimctl()
        simctl.handler = { arguments in
            arguments.first == "list"
                ? Data(#"{"devices":{"\#(iosRuntime)":[{"udid":"t","name":"SimPilot t","state":"\#(simctl.commands.contains(["shutdown", "t"]) ? "Shutdown" : "Booted")","isAvailable":true}]}}"#.utf8)
                : Data()
        }
        try await registry.update { $0.append(Claim(udid: "t", owner: "me", temporary: true, lastUsed: Date())) }
        cli = AgentCLI(
            claims: ClaimService(service: SimulatorService(simctl: simctl), registry: registry),
            owner: "me", directory: folder)
        cli.ui = app
        app.onStop = { XCTAssertFalse(simctl.commands.contains(["shutdown", "t"]), "stopped too late") }
        let released = await cli.run(["release"])
        XCTAssertEqual(released.status, 0, released.text)
        XCTAssertTrue(app.stopped)
        XCTAssertTrue(simctl.commands.contains(["delete", "t"]))
    }
}
