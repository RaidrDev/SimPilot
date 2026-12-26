import XCTest
@testable import simpilot

/// A scripted app: tapping and typing change what the next read returns.
private final class FakeApp: SimulatorUI, @unchecked Sendable {
    var elements: [UIElement] = [
        UIElement(kind: .heading, label: "Probe"),
        UIElement(kind: .text, label: "Count: 0", identifier: "count"),
        UIElement(kind: .button, label: "Increment"),
        UIElement(kind: .field, label: "", value: "Your name", identifier: "name"),
        UIElement(kind: .button, label: "Crash"),
    ]
    var crashed = false
    private(set) var presses: [String] = []
    private var count = 0

    struct Screen: UIScreen {
        let elements: [UIElement]
        let app: FakeApp

        func press(_ index: Int, anyway: Bool) throws {
            app.presses.append(elements[index].label)
            if elements[index].label == "Increment" {
                app.count += 1
                app.elements[1].label = "Count: \(app.count)"
            }
            if elements[index].label == "Crash" { app.crashed = true }
        }

        func setText(_ text: String, at index: Int, anyway: Bool, rewrites: Bool) throws -> String? {
            app.elements[index].value = text
            return nil
        }
        func scroll(_ direction: ScrollDirection, at index: Int?) throws {
            if let index { app.presses.append("\(direction) \(elements[index].label)") }
        }
        func submit() throws { app.presses.append("return") }
    }

    private(set) var prepared = 0
    private(set) var stopped: [String] = []

    func prepare(_ device: SimDevice, closing: String?) async throws { prepared += 1 }
    func stop(udid: String) { stopped.append(udid) }
    func screen(of device: SimDevice) async throws -> UIScreen { Screen(elements: elements, app: self) }
}

final class DriveTests: XCTestCase {
    private let fake = FakeSimctl()
    private let app = FakeApp()
    private var cli: AgentCLI!
    private var folder: URL!

    override func setUp() async throws {
        folder = try temporaryDirectory(for: self)
        let app = app
        fake.handler = { arguments in
            switch arguments.first {
            case "list": return deviceListJSON([("d", "Booted", true)])
            case "spawn" where arguments[2] == "launchctl":
                return Data((app.crashed ? "-\t0\tUIKitApplication:com.x[1]" : "77\t0\tUIKitApplication:com.x[1]").utf8)
            case "spawn" where arguments[2] == "log":
                return Data("Timestamp Ty\n2026-12-25 20:12:15.137 Df x[1:2] main.swift:18: Fatal error: boom\n".utf8)
            case "io":
                try Data("png".utf8).write(to: URL(fileURLWithPath: arguments[4]))
                return Data()
            default: return Data()
            }
        }
        let registry = ClaimRegistry(file: folder.appendingPathComponent("claims.json"))
        cli = AgentCLI(
            claims: ClaimService(service: SimulatorService(simctl: fake), registry: registry),
            owner: "me", directory: folder)
        cli.ui = app
        cli.pause = { _ in }
        _ = await cli.run(["claim", "--device", "d"])
    }

    private func run(_ words: String...) async -> AgentCLI.Output { await cli.run(words) }

    func testLaunchPrintsTheScreen() async {
        let output = await run("launch", "--bundle", "com.x")
        XCTAssertEqual(output.status, 0, output.text)
        XCTAssertEqual(output.text.components(separatedBy: "\n").prefix(3), [
            "launched com.x", "@1 heading \"Probe\"", "@2 text \"Count: 0\" #count",
        ])
    }

    func testActionsAnswerWithOnlyWhatChanged() async {
        _ = await run("launch", "--bundle", "com.x")
        let tap = await run("tap", "Increment")
        XCTAssertEqual(tap.text, "- text \"Count: 0\" #count\n+ @2 text \"Count: 1\" #count")
        let typed = await run("type", "#name", "Ada Lovelace")
        XCTAssertTrue(typed.text.contains("+ @4 field #name =\"Ada Lovelace\""), typed.text)
        let nothing = await run("scroll", "down")
        XCTAssertEqual(nothing.text, "(no visible change)")
    }

    func testNumbersAndSubstringsAndAmbiguity() async throws {
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("tap", "@3")
        _ = await run("tap", "incre")
        XCTAssertEqual(app.presses, ["Increment", "Increment"])

        app.elements.append(UIElement(kind: .button, label: "Increment"))
        let several = await run("tap", "Increment")
        XCTAssertEqual(several.status, 1)
        XCTAssertTrue(several.message.contains("@3") && several.message.contains("@6"), several.message)
        let missing = await run("tap", "Nope")
        XCTAssertEqual(missing.status, 1)
        XCTAssertEqual(app.presses.count, 2)
    }

    func testAMissShowsTheScreenAndItsNumbers() async {
        _ = await run("launch", "--bundle", "com.x")
        app.elements.insert(UIElement(kind: .button, label: "Not now"), at: 0)
        let miss = await run("tap", "Welcome")
        XCTAssertTrue(miss.text.hasPrefix("error: Nothing on screen matches “Welcome”.\nOn screen:\n@1 button"), miss.text)
        _ = await run("tap", "@1")
        XCTAssertEqual(app.presses, ["Not now"])
        let waited = await run("wait", "Welcome", "--timeout", "1")
        XCTAssertTrue(waited.text.contains("did not appear") && waited.text.contains("@4 button"), waited.text)
    }

    func testAnOptionalDialogIsSkippedWhenItIsNotThere() async throws {
        _ = await run("launch", "--bundle", "com.x")
        let skipped = await run("tap", "Not now", "--if-present")
        XCTAssertEqual(skipped.text, "(not there: Not now)")
        app.elements.append(UIElement(kind: .button, label: "Not now"))
        _ = await run("tap", "Not now", "--if-present")
        XCTAssertEqual(app.presses, ["Not now"])
        _ = await run("save", "d.flow")
        let text = try String(contentsOf: folder.appendingPathComponent("d.flow"), encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "tap \"Not now\" --if-present").count, 3, text)
    }

    func testFreshReinstallsOnlyATemporarySimulator() async {
        let refused = await run("launch", "--bundle", "com.x", "--fresh")
        XCTAssertEqual(refused.status, 64, "the claimed simulator is the person's own")
        XCTAssertFalse(fake.commands.contains { $0.first == "uninstall" })
    }

    func testANumberFollowsItsElementWhenTheScreenShifts() async {
        _ = await run("launch", "--bundle", "com.x")
        app.elements.insert(UIElement(kind: .text, label: "Banner"), at: 0)
        _ = await run("tap", "@3")
        XCTAssertEqual(app.presses, ["Increment"])
    }

    func testACrashFailsTheStepAndSaysWhy() async {
        _ = await run("launch", "--bundle", "com.x")
        let output = await run("tap", "Crash")
        XCTAssertEqual(output.status, 1)
        XCTAssertTrue(output.message.contains("com.x is not running"), output.message)
        XCTAssertTrue(output.message.contains("Fatal error: boom"), output.message)
    }

    func testExpectChecksValuesAndIsRecorded() async throws {
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("type", "name", "Ada")
        let right = await run("expect", "#name", "--value", "Ada")
        XCTAssertEqual(right.text, "ok")
        let wrong = await run("expect", "#name", "--value", "Bob")
        XCTAssertEqual(wrong.status, 1)
        XCTAssertTrue(wrong.text.contains("holds “Ada”, not “Bob”"), wrong.text)
        _ = await run("save", "e.flow")
        let text = try String(contentsOf: folder.appendingPathComponent("e.flow"), encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("type #name Ada\nexpect #name --value Ada\n"), text)
        let replay = await run("run", "e.flow")
        XCTAssertEqual(replay.status, 0, replay.text)
    }

    func testPartOfASentenceIsNotTapped() async {
        app.elements.append(UIElement(kind: .text, label: "Count the days back"))
        _ = await run("launch", "--bundle", "com.x")
        let miss = await run("tap", "back")
        XCTAssertEqual(miss.status, 1, miss.text)
        XCTAssertEqual(app.presses, [])
        let seen = await run("expect", "days back", "--partial")
        XCTAssertEqual(seen.status, 0, "checking that text is there still matches part of it")
    }

    func testSeveralStepsAnswerOnceWithWhatChanged() async {
        _ = await run("launch", "--bundle", "com.x")
        let output = await run("do", "tap Increment", "tap Increment", "expect \"Count: 2\"")
        XCTAssertEqual(output.text, "done: 3 steps\n- text \"Count: 0\" #count\n+ @2 text \"Count: 2\" #count")
        let stopped = await run("do", "tap Increment", "tap Nope", "tap Increment")
        XCTAssertEqual(stopped.status, 1)
        XCTAssertTrue(stopped.text.hasPrefix("stopped at step 2 of 3: tap Nope\n"), stopped.text)
        XCTAssertEqual(app.presses.count, 3)
    }

    func testExpectChecksWhatMustNotBePossible() async throws {
        app.elements[2].enabled = false
        _ = await run("launch", "--bundle", "com.x")
        let disabled = await run("expect", "Increment", "--disabled")
        XCTAssertEqual(disabled.status, 0, disabled.text)
        let enabled = await run("expect", "Increment", "--enabled")
        XCTAssertTrue(enabled.text.contains("is disabled, not enabled"), enabled.text)
        _ = await run("save", "f.flow")
        let text = try String(contentsOf: folder.appendingPathComponent("f.flow"), encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("expect Increment --disabled\n"), text)
    }

    func testShiftedNumbersAreSaid() {
        let a = UIElement(kind: .button, label: "A"), b = UIElement(kind: .button, label: "B")
        let new = UIElement(kind: .button, label: "New")
        XCTAssertEqual(UIDriver.changes(from: [a, b], to: [a, b, new]), ["+ @3 button \"New\""])
        XCTAssertEqual(UIDriver.changes(from: [a, b], to: [new, a, b]).last,
                       "(numbers have shifted: `look` before using @n)")
    }

    func testSwipeIsNamedAfterTheFinger() async {
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("swipe", "left", "Increment")
        XCTAssertEqual(app.presses, ["right Increment"], "a finger going left shows what is to the right")
    }

    func testAfterACrashAMissSaysTheAppIsGone() async {
        _ = await run("launch", "--bundle", "com.x")
        app.crashed = true
        let miss = await run("tap", "Welcome")
        XCTAssertTrue(miss.message.contains("com.x is not running"), miss.message)
    }

    func testTypingCanSubmitAndTheFlowKeepsIt() async throws {
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("type", "Your name", "Ada", "--submit")
        XCTAssertEqual(app.presses, ["return"])
        _ = await run("save", "c.flow")
        let text = try String(contentsOf: folder.appendingPathComponent("c.flow"), encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("type #name Ada --submit\n"), text)
    }

    func testTheRunnerStartsBeforeTheAppAndStopsOnRelease() async {
        _ = await run("launch", "--bundle", "com.x")
        XCTAssertEqual(app.prepared, 1)
        _ = await run("release")
        XCTAssertEqual(app.stopped, ["d"])
    }

    func testADisabledButtonIsNotTapped() async {
        app.elements[2].enabled = false
        let look = await run("look", "--match", "incre")
        XCTAssertEqual(look.text, "@3 button \"Increment\" (disabled)")
        let tap = await run("tap", "Increment")
        XCTAssertEqual(tap.status, 1)
        XCTAssertEqual(app.presses, [])
    }

    func testWaitAndItsOpposite() async {
        let there = await run("wait", "Increment")
        XCTAssertEqual(there.status, 0)
        let never = await run("wait", "Welcome", "--timeout", "1")
        XCTAssertEqual(never.status, 1)
        let gone = await run("wait", "Welcome", "--gone")
        XCTAssertEqual(gone.status, 0)
    }

    func testWhatWasDoneSavesAsAFlowThatReplays() async throws {
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("tap", "@3")
        _ = await run("type", "name", "Ada Lovelace")
        _ = await run("tap", "Nope")
        let saved = await run("save", "flows/a.flow")
        XCTAssertEqual(saved.status, 0, saved.text)
        let file = folder.appendingPathComponent("flows/a.flow")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "\n").dropFirst(2).joined(separator: "\n"), """
        launch --bundle com.x
        tap Increment
        type #name "Ada Lovelace"

        """)

        try (text + "# check\nexpect \"Count: 2\"\nexpect-gone Welcome\n").write(to: file, atomically: true, encoding: .utf8)
        let replay = await run("run", "flows/a.flow", "--report", "out")
        XCTAssertEqual(replay.status, 0, replay.text)
        let report = try String(contentsOf: folder.appendingPathComponent("out/report.md"), encoding: .utf8)
        XCTAssertTrue(report.hasPrefix("# a.flow: passed"), report)
        XCTAssertTrue(report.contains("step-4.png"))
    }

    func testAFailingFlowStopsThereAndReportsIt() async throws {
        let file = folder.appendingPathComponent("b.flow")
        try "expect Probe\ntap Nope\ntap Increment\n".write(to: file, atomically: true, encoding: .utf8)
        let output = await run("run", "b.flow")
        XCTAssertEqual(output.status, 1)
        XCTAssertTrue(output.text.hasPrefix("stopped: 2 of 3 steps\nfailed at line 2: tap Nope\n"), output.text)
        XCTAssertEqual(app.presses, [])

        try "release\n".write(to: file, atomically: true, encoding: .utf8)
        let refused = await run("run", "b.flow")
        XCTAssertEqual(refused.status, 64)
    }

    func testFlowWordsSurviveQuoting() throws {
        for words in [["tap", "Say \"hi\""], ["type", "#a", ""], ["type", "f", #"a\b c"#], ["tap", "Añadir"]] {
            XCTAssertEqual(try FlowFile.words(FlowFile.line(words)), words)
        }
        XCTAssertThrowsError(try FlowFile.words("tap \"open"))
        XCTAssertEqual(try FlowFile.steps("# c\n\n#name\ntap a").map(\.number), [3, 4])
    }
}
