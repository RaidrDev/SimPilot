import XCTest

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

        func press(_ index: Int) throws {
            app.presses.append(elements[index].label)
            if elements[index].label == "Increment" {
                app.count += 1
                app.elements[1].label = "Count: \(app.count)"
            }
            if elements[index].label == "Crash" { app.crashed = true }
        }

        func setText(_ text: String, at index: Int) throws { app.elements[index].value = text }
        func scroll(_ direction: ScrollDirection, at index: Int?) throws {}
        func submit() throws { app.presses.append("return") }
    }

    /// Only a deep read shows these, like the inside of a web view.
    var hidden: [UIElement] = []
    private(set) var deepReads = 0

    func screen(of device: SimDevice, deep: Bool) async throws -> UIScreen {
        if deep { deepReads += 1 }
        return Screen(elements: elements + (deep ? hidden : []), app: self)
    }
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

    func testTypingCanSubmitAndTheFlowKeepsIt() async throws {
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("type", "Your name", "Ada", "--submit")
        XCTAssertEqual(app.presses, ["return"])
        _ = await run("save", "c.flow")
        let text = try String(contentsOf: folder.appendingPathComponent("c.flow"), encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("type #name Ada --submit\n"), text)
    }

    func testWhatTheTreeHidesIsFoundByLookingDeeper() async {
        app.hidden = [UIElement(kind: .button, label: "Web button")]
        _ = await run("launch", "--bundle", "com.x")
        let shallow = await run("look")
        XCTAssertFalse(shallow.text.contains("Web button"))
        XCTAssertEqual(app.deepReads, 0, "a full screen isn't read twice")
        let tap = await run("tap", "Web button")
        XCTAssertEqual(tap.status, 0, tap.text)
        XCTAssertEqual(app.presses, ["Web button"])
        let wait = await run("wait", "Web button", "--timeout", "3")
        XCTAssertEqual(wait.status, 0)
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
        XCTAssertEqual(text.components(separatedBy: "\n").dropFirst().joined(separator: "\n"), """
        launch --bundle com.x
        tap Increment
        type #name "Ada Lovelace"

        """)

        try (text + "# check\nexpect \"Count: 2\"\n").write(to: file, atomically: true, encoding: .utf8)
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
        XCTAssertTrue(output.text.contains("\"line\" : 2"), output.text)
        XCTAssertEqual(app.presses, [])

        try "release\n".write(to: file, atomically: true, encoding: .utf8)
        let refused = await run("run", "b.flow")
        XCTAssertEqual(refused.status, 64)
    }

    func testTheKeyboardIsOneLine() {
        let button = { (label: String, id: String) in UIElement(kind: .button, label: label, identifier: id) }
        let screen = [button("Back", ""), UIElement(kind: .field, label: "Name")]
            + "qwertyuiopasdfghjkl".map { button(String($0), "") }
            + [button("shift", "shift"), button("delete", "delete"), button(" ", "space"), button("intro", "Return"),
               button("Next", "Next:"), button("Dictate", "dictation")]
        XCTAssertEqual(UIElement.keyboardRange(in: screen), 2...(screen.count - 1))
        XCTAssertNil(UIElement.keyboardRange(in: [button("1", ""), button("2", ""), button("OK", "")]))
        let below = screen + [UIElement(kind: .text, label: "Footer")]
        XCTAssertEqual(UIElement.keyboardRange(in: below)?.upperBound, screen.count - 1)
    }

    func testFlowWordsSurviveQuoting() throws {
        for words in [["tap", "Say \"hi\""], ["type", "#a", ""], ["type", "f", #"a\b c"#], ["tap", "Añadir"]] {
            XCTAssertEqual(try FlowFile.words(FlowFile.line(words)), words)
        }
        XCTAssertThrowsError(try FlowFile.words("tap \"open"))
        XCTAssertEqual(try FlowFile.steps("# c\n\n#name\ntap a").map(\.number), [3, 4])
    }
}
