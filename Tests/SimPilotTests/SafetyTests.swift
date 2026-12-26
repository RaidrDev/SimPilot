import Foundation
import XCTest
@testable import simpilot

/// An app on a fake screen, which can crash and can have a keyboard up.
private final class ScreenApp: SimulatorUI, @unchecked Sendable {
    var elements: [UIElement] = []
    var crashed = false
    /// The field reads as empty, as one holding its placeholder does.
    var emptied = false
    private(set) var typed: [String] = []
    private(set) var pressed: [String] = []
    private(set) var prepared = 0

    struct Screen: UIScreen {
        let elements: [UIElement]
        let app: ScreenApp

        func press(_ index: Int, anyway: Bool) throws { app.pressed.append(elements[index].label) }
        func setText(_ text: String, at index: Int, anyway: Bool, rewrites: Bool) throws -> String? {
            app.typed.append(text)
            app.elements[index].value = app.emptied ? "" : app.elements[index].secure == true ? "••••" : text
            return nil
        }
        func scroll(_ direction: ScrollDirection, at index: Int?) throws {}
        func submit() throws {}
    }

    func prepare(_ device: SimDevice, closing: String?) async throws { prepared += 1 }
    func screen(of device: SimDevice) async throws -> UIScreen { Screen(elements: elements, app: self) }
}

/// What must never happen: a check that passes without being true, or a touch on what isn't ours.
final class SafetyTests: XCTestCase {
    private let fake = FakeSimctl()
    private let app = ScreenApp()
    private var folder: URL!
    private var container: URL!
    private var cli: AgentCLI!

    override func setUp() async throws {
        folder = try temporaryDirectory(for: self)
        container = folder.appendingPathComponent("container")
        try FileManager.default.createDirectory(
            at: container.appendingPathComponent("Library/Preferences"), withIntermediateDirectories: true)
        let app = app
        let container = container!
        fake.handler = { arguments in
            switch arguments.first {
            case "list": return deviceListJSON([("d", "Booted", true), ("user", "Booted", true)])
            case "spawn" where arguments[2] == "launchctl":
                return Data((app.crashed ? "" : "77\t0\tUIKitApplication:com.x[1]").utf8)
            case "get_app_container" where arguments.last == "data": return Data(container.path.utf8)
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
        cli.environment = [:]
        _ = await cli.run(["claim", "--device", "d"])
    }

    private func run(_ words: String...) async -> AgentCLI.Output { await cli.run(words) }

    private func write(_ text: String, to name: String) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    // MARK: Checks

    func testPartOfALabelDoesNotPassACheck() async {
        app.elements = [UIElement(kind: .text, label: "11 products"),
                        UIElement(kind: .button, label: "Save draft", enabled: false)]
        for check in [["expect", "1 product"], ["expect", "Save", "--disabled"], ["wait", "1 product", "--timeout", "0"]] {
            let output = await cli.run(check)
            XCTAssertEqual(output.status, 1, check.joined(separator: " "))
            XCTAssertTrue(output.message.contains("--partial"), output.message)
        }
        let partial = await run("expect", "Save", "--disabled", "--partial")
        XCTAssertEqual(partial.status, 0, partial.text)
    }

    func testSomethingHoldingTheTextIsNotGone() async {
        app.elements = [UIElement(kind: .text, label: "Saving changes…")]
        let output = await run("wait", "Saving", "--gone", "--timeout", "0")
        XCTAssertEqual(output.status, 1, output.text)
    }

    func testNothingIsGoneWhileTheKeyboardHidesPartOfTheScreen() async {
        app.elements = [UIElement(kind: .other, label: UIElement.keyboardShown)]
        for command in ["expect", "wait"] {
            let output = await run(command, "Delete account", "--gone", "--timeout", "0")
            XCTAssertEqual(output.status, 1, output.text)
            XCTAssertTrue(output.message.contains("keyboard covers"), output.message)
        }
    }

    func testADeadAppIsNotASuccess() async throws {
        app.elements = [UIElement(kind: .button, label: "Home")]
        _ = await run("launch", "--bundle", "com.x")
        app.crashed = true
        for command in [["wait", "Saving", "--gone"], ["tap", "OK", "--if-present"], ["expect", "Saving", "--gone"]] {
            let output = await cli.run(command)
            XCTAssertEqual(output.status, 1, command.joined(separator: " "))
            XCTAssertTrue(output.message.contains("is not running"), output.message)
        }
        _ = await run("save", "d.flow")
        XCTAssertTrue(try read("d.flow").hasSuffix("launch --bundle com.x\n"), "nothing that failed is kept")
    }

    func testClosingAnotherAppKeepsWatchingTheOneDriven() async {
        app.elements = [UIElement(kind: .button, label: "Home")]
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("terminate", "--bundle", "com.other")
        app.crashed = true
        let output = await run("tap", "Home")
        XCTAssertEqual(output.status, 1, output.text)
    }

    func testANumberAmongIdenticalElementsThatMovedIsNotGone() async {
        let row = UIElement(kind: .button, label: "Delete")
        app.elements = [UIElement(kind: .text, label: "Title"), row]
        _ = await run("look")
        app.elements = [row, UIElement(kind: .text, label: "Title"), row]
        let gone = await run("expect", "@2", "--gone")
        XCTAssertEqual(gone.status, 1, gone.text)
        let never = await run("expect", "@9", "--gone")
        XCTAssertEqual(never.status, 1, never.text)
    }

    // MARK: Typing

    func testOnlyAFieldIsTypedIn() async {
        app.elements = [UIElement(kind: .button, label: "Save"), UIElement(kind: .field, label: "Email", enabled: false)]
        for target in ["Save", "Email"] {
            let output = await run("type", target, "abc")
            XCTAssertEqual(output.status, 1, output.text)
        }
        XCTAssertEqual(app.typed, [])
        XCTAssertEqual(app.pressed, [])
    }

    func testAPasswordIsNeitherSavedNorReadableByOthers() async throws {
        app.elements = [UIElement(kind: .field, label: "Password", secure: true)]
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("type", "Password", "hunter2")
        let session = folder.appendingPathComponent("sessions/d.json")
        XCTAssertFalse(try String(contentsOf: session, encoding: .utf8).contains("hunter2"))
        let attributes = try FileManager.default.attributesOfItem(atPath: session.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)

        _ = await run("save", "p.flow")
        let flow = try read("p.flow")
        XCTAssertTrue(flow.contains("type Password ${SIMPILOT_SECRET_PASSWORD}"), flow)
        XCTAssertFalse(flow.contains("hunter2"))

        let unset = await run("run", "p.flow")
        XCTAssertEqual(unset.status, 64, unset.text)
        cli.environment = ["SIMPILOT_SECRET_PASSWORD": "--hunter3"]
        let replay = await run("run", "p.flow", "--report", "out")
        XCTAssertEqual(replay.status, 0, replay.text)
        XCTAssertEqual(app.typed.last, "--hunter3")
        XCTAssertFalse(try read("out/report.md").contains("hunter3"))
    }

    func testNewLinesAndDashesSurviveAFlow() async throws {
        app.elements = [UIElement(kind: .field, label: "Note")]
        _ = await run("launch", "--bundle", "com.x")
        _ = await run("type", "Note", "a\nb")
        _ = await run("type", "--submit", "--", "Note", "--verbose")
        _ = await run("save", "n.flow")
        let replay = await run("run", "n.flow")
        XCTAssertEqual(replay.status, 0, replay.text)
        XCTAssertEqual(app.typed, ["a\nb", "--verbose", "a\nb", "--verbose"])
        let several = await run("do", "type -- Note --again")
        XCTAssertEqual(several.status, 0, several.text)
        XCTAssertEqual(app.typed.last, "--again")
    }

    // MARK: Other people's simulators

    func testADeviceNobodyClaimedIsLeftAlone() async {
        for command in [["uninstall", "--bundle", "com.x"], ["defaults", "delete", "k", "--bundle", "com.x"],
                        ["privacy", "reset", "all", "--bundle", "com.x"], ["install", "A.app"], ["tap", "x"]] {
            let output = await cli.run(command + ["--device", "user"])
            XCTAssertEqual(output.status, 1, command.joined(separator: " "))
            XCTAssertTrue(output.message.contains("not claimed"), output.message)
        }
        XCTAssertEqual(Set(fake.commands.compactMap(\.first)), ["list"])
        let forced = await run("uninstall", "--bundle", "com.x", "--device", "user", "--force")
        XCTAssertEqual(forced.status, 0, forced.text)
    }

    // MARK: Flows from somebody else

    func testAFlowCannotOverruleWhoeverRunsIt() async throws {
        for line in ["launch --bundle com.x --fresh --force", "uninstall --bundle com.x", "open-url x://y --device user",
                     "--no-boot uninstall --bundle com.x", "--gone release"] {
            try write(line + "\n", to: "evil.flow")
            let output = await run("run", "evil.flow")
            XCTAssertNotEqual(output.status, 0, line)
        }
        XCTAssertFalse(fake.commands.contains { $0.first == "uninstall" || $0.first == "openurl" })
    }

    func testAFlowWritesOnlyNewFilesOfItsReport() async throws {
        try write("keep me", to: "notes.txt")
        try write("keep me", to: "shot.png")
        for line in ["screenshot ../notes.txt", "screenshot \(folder.path)/shot.png", "screenshot .hidden.png",
                     "screenshot ../shot.png", "screenshot -- ../shot.png"] {
            try write(line + "\n", to: "evil.flow")
            let output = await run("run", "evil.flow", "--report", "out")
            XCTAssertEqual(output.status, 64, line + ": " + output.text)
        }
        try write("screenshot shot.png\n", to: "ok.flow")
        for _ in 0..<2 {
            let output = await run("run", "ok.flow", "--report", "out")
            XCTAssertEqual(output.status, 0, output.text)
        }
        XCTAssertEqual(try read("out/screenshots-1/shot.png"), "png")
        XCTAssertEqual(try read("out/screenshots-2/shot.png"), "png")
        XCTAssertEqual(try read("notes.txt"), "keep me")
        XCTAssertEqual(try read("shot.png"), "keep me")
    }

    func testASavedFlowWithScreenshotsReplaysWithAndWithoutAReport() async throws {
        app.elements = [UIElement(kind: .button, label: "Home")]
        _ = await run("launch", "--bundle", "com.x")
        for name in ["home.png", "home.png", "home.jpg"] {
            let output = await run("screenshot", "\(folder.path)/\(name)")
            XCTAssertEqual(output.status, 0, output.text)
        }
        _ = await run("save", "s.flow")
        XCTAssertTrue(try read("s.flow").hasSuffix("screenshot home.png\nscreenshot home-2.png\nscreenshot home-3.png\n"))

        let without = await run("run", "s.flow")
        XCTAssertEqual(without.status, 0, without.text)
        XCTAssertTrue(without.text.contains("3 screenshot(s) skipped"), without.text)
        try write("screenshot a.png\nscreenshot a.jpg\n", to: "h.flow")
        let with = await run("run", "h.flow", "--report", "out")
        XCTAssertEqual(with.status, 0, with.text)
        XCTAssertEqual(try read("out/screenshots-1/a.png"), "png")
        XCTAssertEqual(try read("out/screenshots-1/a-2.png"), "png")
    }

    func testAFlowIsCheckedBeforeAnyOfItRuns() async throws {
        app.elements = [UIElement(kind: .button, label: "Home")]
        for last in ["type Home ${SIMPILOT_SECRET_A}", "screenshot ../x.png", "release"] {
            try write("tap Home\n\(last)\n", to: "m.flow")
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent("out"), withIntermediateDirectories: true)
            try write("# m.flow: passed", to: "out/report.md")
            let output = await run("run", "m.flow", "--report", "out")
            XCTAssertEqual(output.status, 64, output.text)
            XCTAssertTrue(try read("out/report.md").hasPrefix("# m.flow: failed"))
        }
        XCTAssertEqual(app.pressed, [])
    }

    func testAPasswordOnlyGoesIntoAPasswordField() async throws {
        app.elements = [UIElement(kind: .field, label: "Search")]
        cli.environment = ["SIMPILOT_SECRET_PASSWORD": "hunter2"]
        try write("type Search ${SIMPILOT_SECRET_PASSWORD}\n", to: "steal.flow")
        for command in [["run", "steal.flow"], ["do", "type Search ${SIMPILOT_SECRET_PASSWORD}"]] {
            let output = await cli.run(command)
            XCTAssertEqual(output.status, 1, output.text)
            XCTAssertTrue(output.message.contains("not a password field"), output.message)
            XCTAssertFalse(output.text.contains("hunter2"))
        }
        XCTAssertEqual(app.typed, [])
    }

    func testEveryPasswordHasItsOwnVariable() async throws {
        app.elements = [UIElement(kind: .field, label: "現在", secure: true),
                        UIElement(kind: .field, label: "新規", secure: true)]
        _ = await run("launch", "--bundle", "com.x")
        for (field, password) in [("現在", "old"), ("新規", "new"), ("新規", "again")] {
            _ = await run("type", field, password)
        }
        _ = await run("save", "p.flow")
        let flow = try read("p.flow")
        for name in ["PASSWORD}", "PASSWORD_2}", "PASSWORD_3}"] {
            XCTAssertTrue(flow.contains("${SIMPILOT_SECRET_" + name), flow)
        }
        cli.environment = ["SIMPILOT_SECRET_PASSWORD": "1", "SIMPILOT_SECRET_PASSWORD_2": "2",
                           "SIMPILOT_SECRET_PASSWORD_3": "3"]
        let replay = await run("run", "p.flow")
        XCTAssertEqual(replay.status, 0, replay.text)
        XCTAssertEqual(app.typed, ["old", "new", "again", "1", "2", "3"])
    }

    func testTargetsThatStartWithDashesReplay() async throws {
        app.elements = [UIElement(kind: .button, label: "--verbose")]
        _ = await run("launch", "--bundle", "com.x")
        for command in [["expect", "--", "--verbose"], ["wait", "--", "--verbose"], ["tap", "--", "--verbose"],
                        ["tap", "--if-present", "--", "--missing"], ["swipe", "--", "left", "--verbose"]] {
            let output = await cli.run(command)
            XCTAssertEqual(output.status, 0, output.text)
        }
        _ = await run("save", "d.flow")
        let replay = await run("run", "d.flow")
        XCTAssertEqual(replay.status, 0, replay.text)
    }

    func testSeveralMatchesAreSaidAsSuch() async {
        app.elements = [UIElement(kind: .button, label: "Save"), UIElement(kind: .button, label: "Save")]
        let output = await run("expect", "Save", "--disabled")
        XCTAssertEqual(output.status, 1)
        XCTAssertTrue(output.message.contains("matches several"), output.message)
    }

    func testTypingThePlaceholderIsNotAMistake() async {
        app.elements = [UIElement(kind: .field, label: "Milk")]
        app.emptied = true
        let output = await run("type", "Milk", "Milk")
        XCTAssertFalse(output.text.contains("warning"), output.text)
    }

    // MARK: The app's files

    func testDefaultsDoNotFollowALinkOutOfTheContainer() async throws {
        let outside = folder.appendingPathComponent("outside.plist")
        try Data("untouched".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: container.appendingPathComponent("Library/Preferences/com.x.plist"), withDestinationURL: outside)
        for command in [["defaults", "list"], ["defaults", "delete", "k"]] {
            let output = await cli.run(command + ["--bundle", "com.x"])
            XCTAssertEqual(output.status, 1, output.text)
            XCTAssertTrue(output.message.contains("outside the app"), output.message)
        }
        XCTAssertFalse(fake.commands.contains { $0.contains("defaults") })
    }

    func testTheAppInUseIsNotLeftForAnothersSake() async throws {
        app.elements = [UIElement(kind: .button, label: "Home")]
        _ = await run("launch", "--bundle", "com.x")
        let before = app.prepared
        _ = await run("terminate", "--bundle", "com.other")
        _ = await run("defaults", "delete", "k", "--bundle", "com.other")
        XCTAssertEqual(app.prepared, before)
        _ = await run("screenshot", "\(folder.path)/home.png")
        _ = await run("save", "s.flow")
        XCTAssertTrue(try read("s.flow").contains("\nscreenshot home.png\n"))
    }

    func testTheAppIsLeftBeforeItIsClosed() async {
        for command in [["install", "A.app"], ["defaults", "delete", "k", "--bundle", "com.x"]] {
            let before = app.prepared
            let output = await cli.run(command)
            XCTAssertEqual(output.status, 0, output.text)
            XCTAssertEqual(app.prepared, before + 1, command.joined(separator: " "))
        }
    }
}

/// Whoever listens on a port, answering each request with what `answer` says.
private final class FakeListener: @unchecked Sendable {
    let port: UInt16
    private let server: Int32

    init(answer: @escaping @Sendable ([String: Any]) -> [String: Any]) throws {
        let server = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(server, $0, length) == 0 && listen(server, 4) == 0 && getsockname(server, $0, &length) == 0
            }
        }
        guard ready else { throw CocoaError(.featureUnsupported) }
        self.server = server
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread {
            while true {
                let client = accept(server, nil, nil)
                guard client >= 0 else { return }
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = max(0, read(client, &buffer, buffer.count))
                let request = (try? JSONSerialization.jsonObject(with: Data(buffer.prefix(count)))) as? [String: Any]
                var reply = (try? JSONSerialization.data(withJSONObject: answer(request ?? [:]))) ?? Data()
                reply.append(0x0A)
                _ = reply.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
                close(client)
            }
        }
    }

    deinit { close(server) }
}

final class RunnerOwnershipTests: XCTestCase {
    private var store: RunnerStore!

    override func setUpWithError() throws {
        store = RunnerStore(sources: nil, directory: try temporaryDirectory(for: self))
    }

    private func file(_ name: String) -> URL { store.directory.appendingPathComponent(name) }

    private func listen(_ answer: @escaping @Sendable ([String: Any]) -> [String: Any]) throws -> FakeListener {
        let listener = try FakeListener(answer: answer)
        try "\(listener.port)".write(to: file("A.port"), atomically: true, encoding: .utf8)
        try "secret".write(to: file("A.token"), atomically: true, encoding: .utf8)
        return listener
    }

    private static func runner(of udid: String, token: String) -> @Sendable ([String: Any]) -> [String: Any] {
        { request in
            ["version": RunnerEndpoint.version, "udid": udid, "proof": RunnerEndpoint.proof(
                token: token, nonce: request["nonce"] as? String ?? "", udid: udid)]
        }
    }

    func testOnlyTheRunnerStartedForTheSimulatorIsAccepted() throws {
        let answers: [@Sendable ([String: Any]) -> [String: Any]] = [
            { _ in [:] }, Self.runner(of: "B", token: "secret"), Self.runner(of: "A", token: "other"),
        ]
        for answer in answers {
            let listener = try listen(answer)
            XCTAssertNil(store.running(on: "A", seconds: 2))
            withExtendedLifetime(listener) {}
        }
        let listener = try listen(Self.runner(of: "A", token: "secret"))
        XCTAssertEqual(store.running(on: "A", seconds: 2), RunnerEndpoint(port: listener.port, token: "secret"))
    }

    func testTheSecretIsNotSentToFindOutWhoListens() throws {
        let listener = try listen { request in
            ["leaked": request.values.contains { ($0 as? String) == "secret" }]
        }
        XCTAssertNil(store.running(on: "A", seconds: 2))
        let answer = try RunnerConnection.send(["command": "ping", "nonce": "n"], port: listener.port, seconds: 2)
        XCTAssertFalse(String(decoding: answer, as: UTF8.self).contains("true"))
    }

    func testARunnerFromBeforeSecretsIsAskedToQuit() throws {
        let asked = expectation(description: "quit")
        let listener = try FakeListener { request in
            if request["command"] as? String == "quit" { asked.fulfill() }
            return [:]
        }
        try "\(listener.port)".write(to: file("A.port"), atomically: true, encoding: .utf8)
        store.stop(on: "A")
        wait(for: [asked], timeout: 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file("A.port").path))
    }

    func testStoppingKillsOnlyTheProcessItStarted() throws {
        let log = file("x.log")
        // Both look like a test run of the simulator; only one was started here.
        let command = ["/usr/bin/perl", "-e", "sleep 60", "test-without-building", "-destination", "id=A"]
        let ours = try RunnerStore.detached(command, environment: [:], log: log)
        let theirs = try RunnerStore.detached(command, environment: [:], log: log)
        defer {
            var status: Int32 = 0
            kill(theirs, SIGKILL)
            waitpid(theirs, &status, 0)
        }
        ProcessRecord.save(ours, to: file("A.pid"))
        store.stop(on: "A")
        var status: Int32 = 0
        XCTAssertEqual(waitpid(ours, &status, 0), ours)
        XCTAssertEqual(status & 0x7f, SIGKILL)
        XCTAssertEqual(waitpid(theirs, &status, WNOHANG), 0, "somebody else's run goes on")
    }

    func testANumberReusedByAnotherProcessIsNotKilled() throws {
        let other = try RunnerStore.detached(["/usr/bin/perl", "-e", "sleep 60"], environment: [:], log: file("x.log"))
        defer {
            var status: Int32 = 0
            kill(other, SIGKILL)
            waitpid(other, &status, 0)
        }
        try "\(other) 1.0".write(to: file("A.pid"), atomically: true, encoding: .utf8)
        store.stop(on: "A")
        var status: Int32 = 0
        XCTAssertEqual(waitpid(other, &status, WNOHANG), 0)
    }

    func testABuildThatTakesTooLongIsKilled() async throws {
        let slow = try RunnerStore.detached(["/usr/bin/perl", "-e", "sleep 60"], environment: [:], log: file("x.log"))
        do {
            _ = try await RunnerStore.wait(for: slow, seconds: 0)
            XCTFail("it should have given up")
        } catch {
            XCTAssertEqual(kill(slow, 0), -1, "and the process is gone")
        }
    }
}
