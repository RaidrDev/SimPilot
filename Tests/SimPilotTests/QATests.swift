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

    struct Screen: UIScreen {
        let app: StubbornApp
        let elements = [UIElement(kind: .button, label: "Go"), UIElement(kind: .other, label: "--list")]
        func press(_ index: Int, anyway: Bool) throws { app.anyway.append(anyway) }
        func setText(_ text: String, at index: Int, anyway: Bool) throws -> String? { nil }
        func scroll(_ direction: ScrollDirection, at index: Int?) throws {}
        func submit() throws {}
    }

    func prepare(_ device: SimDevice) async throws { if staysInFront { throw StillInFront() } }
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
