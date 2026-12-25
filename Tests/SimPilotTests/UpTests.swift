import XCTest
@testable import simpilot

/// `xcodebuild` with scripted answers.
private final class FakeTools: ToolRunning, @unchecked Sendable {
    var commands: [[String]] = []
    var buildStatus: Int32 = 0
    var schemes = ["Shop"]

    func run(_ tool: [String], in folder: URL, log: URL) async throws -> Int32 {
        commands.append(tool)
        var output = ""
        var status: Int32 = 0
        if tool.contains("-list") {
            output = "2026-12-25 xcodebuild[1:2] [MT] note {x}\n{\"project\":{\"schemes\":[\(schemes.map { "\"\($0)\"" }.joined(separator: ","))]}}"
        } else if tool.contains("-showBuildSettings") {
            output = """
            2026-12-25 xcodebuild[1:2] [MT] IDERunDestination: nothing to see.
            [{"buildSettings":{"PRODUCT_TYPE":"com.apple.product-type.application","TARGET_BUILD_DIR":"/tmp/p",
              "WRAPPER_NAME":"Shop.app","PRODUCT_BUNDLE_IDENTIFIER":"com.x"}}]
            """
        } else {
            status = buildStatus
            output = "CompileSwift\n/a/View.swift:3:5: error: cannot find 'x' in scope\nld: warning: noise\n"
                + "/a/View.swift:3:5: error: cannot find 'x' in scope\n** BUILD FAILED **\n"
        }
        try output.write(to: log, atomically: true, encoding: .utf8)
        return status
    }
}

final class UpTests: XCTestCase {
    private let fake = FakeSimctl()
    private let tools = FakeTools()
    private var cli: AgentCLI!
    private var folder: URL!

    override func setUp() async throws {
        folder = try temporaryDirectory(for: self)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Shop.xcodeproj"), withIntermediateDirectories: true)
        fake.handler = { arguments in
            switch arguments.first {
            case "list": return deviceListJSON([("d", "Booted", true)])
            case "spawn" where arguments[2] == "launchctl": return Data("77\t0\tUIKitApplication:com.x[1]".utf8)
            default: return Data()
            }
        }
        let registry = ClaimRegistry(file: folder.appendingPathComponent("claims.json"))
        cli = AgentCLI(
            claims: ClaimService(service: SimulatorService(simctl: fake), registry: registry),
            owner: "me", directory: folder)
        cli.tools = tools
        cli.pause = { _ in }
        _ = await cli.run(["claim", "--device", "d"])
    }

    func testBuildsInstallsAndLaunches() async {
        let output = await cli.run(["up"])
        XCTAssertEqual(output.status, 0, output.text)
        XCTAssertTrue(output.text.hasPrefix("built Shop in "), output.text)
        XCTAssertTrue(output.text.contains("launched com.x"), output.text)
        XCTAssertTrue(fake.commands.contains(["install", "d", "/tmp/p/Shop.app"]), "\(fake.commands)")
        XCTAssertTrue(tools.commands.contains { $0.last == "build" && $0.contains("id=d") })
    }

    func testAFailedBuildShowsOnlyItsErrorsOnce() async {
        tools.buildStatus = 65
        let output = await cli.run(["up"])
        XCTAssertEqual(output.status, 1)
        XCTAssertTrue(output.text.hasPrefix(
            "error: The build failed:\n/a/View.swift:3:5: error: cannot find 'x' in scope\nFull log: "), output.text)
        XCTAssertFalse(fake.commands.contains { $0.first == "install" })
    }

    func testSeveralSchemesAreAsked() async {
        tools.schemes = ["One", "Two"]
        let output = await cli.run(["up"])
        XCTAssertEqual(output.status, 64)
        XCTAssertTrue(output.text.contains("One, Two"), output.text)
    }

    func testFindsTheWorkspaceFirstAndALevelDown() throws {
        let other = try temporaryDirectory(for: self).appendingPathComponent("other")
        for path in ["ios/App.xcodeproj", "ios/App.xcworkspace", "build/Old.xcodeproj"] {
            try FileManager.default.createDirectory(
                at: other.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        XCTAssertEqual(try XcodeContainer.find(in: other)?.file.lastPathComponent, "App.xcworkspace")
    }

    func testASpecAtTheRootWinsOverAProjectFurtherDown() async throws {
        let root = try temporaryDirectory(for: self)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Example/Demo.xcodeproj"), withIntermediateDirectories: true)
        try Data("name: Real".utf8).write(to: root.appendingPathComponent("project.yml"))
        var cli: AgentCLI = self.cli
        cli = AgentCLI(claims: cli.claims, owner: "me", directory: root)
        cli.tools = tools
        cli.pause = { _ in }
        _ = await cli.run(["up"])
        XCTAssertEqual(tools.commands.first?.first, "xcodegen", "\(tools.commands)")
        XCTAssertFalse(tools.commands.contains { $0.contains { $0.hasSuffix("Demo.xcodeproj") } })
    }
}
