import XCTest

/// A fake Mac with simulators that can be created, booted and deleted.
private final class FakeMac: @unchecked Sendable {
    struct Device { var name: String; var state: String }
    var devices: [String: Device] = [:]
    private var created = 0

    func answer(_ a: [String]) throws -> Data {
        switch a.first {
        case "list" where a.last == "runtimes":
            return Data(#"""
            {"runtimes":[
              {"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-18-0","version":"18.0","isAvailable":true,"supportedDeviceTypes":[{"name":"iPhone 16","identifier":"t.16"}]},
              {"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-2","version":"26.2","isAvailable":true,"supportedDeviceTypes":[{"name":"iPad","identifier":"t.pad"},{"name":"iPhone 17","identifier":"t.17"},{"name":"iPhone Air","identifier":"t.air"}]}
            ]}
            """#.utf8)
        case "list":
            let entries = devices.map { udid, device in
                #"{"udid":"\#(udid)","name":"\#(device.name)","state":"\#(device.state)","isAvailable":true}"#
            }
            return Data(#"{"devices":{"\#(iosRuntime)":[\#(entries.joined(separator: ","))]}}"#.utf8)
        case "create":
            created += 1
            devices["new\(created)"] = Device(name: a[1], state: "Shutdown")
            return Data("new\(created)\n".utf8)
        case "bootstatus": devices[a[1]]?.state = "Booted"
        case "shutdown": devices[a[1]]?.state = "Shutdown"
        case "delete": devices[a[1]] = nil
        case "ui": return Data((a.count > 3 ? "" : a[2] == "appearance" ? "light" : "large").utf8)
        default: break
        }
        return Data()
    }
}

final class AgentTests: XCTestCase {
    private let fake = FakeSimctl()
    private let mac = FakeMac()
    private var registry: ClaimRegistry!
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try temporaryDirectory(for: self)
        registry = ClaimRegistry(file: folder.appendingPathComponent("claims.json"))
        mac.devices = ["user": .init(name: "iPhone 17 Pro", state: "Booted")]
        fake.handler = { [mac] in try mac.answer($0) }
    }

    private func cli(_ owner: String, later: TimeInterval = 0) -> AgentCLI {
        var claims = ClaimService(service: SimulatorService(simctl: fake), registry: registry)
        claims.now = { Date(timeIntervalSinceReferenceDate: 1000 + later) }
        var cli = AgentCLI(claims: claims, owner: owner, directory: folder)
        cli.pause = { _ in }
        return cli
    }

    private func json(_ output: AgentCLI.Output) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.json.utf8)) as? [String: Any], output.json)
    }

    private var destructive: [[String]] {
        fake.commands.filter { ["delete", "shutdown", "erase"].contains($0.first) }
    }

    func testClaimCreatesOneTemporarySimulatorPerOwner() async throws {
        let first = try json(await cli("a").run(["claim"]))
        let again = try json(await cli("a").run(["claim"]))
        let other = try json(await cli("b").run(["claim", "--type", "iPhone Air"]))

        XCTAssertEqual(first["udid"] as? String, "new1")
        XCTAssertEqual(first["state"] as? String, "Booted")
        XCTAssertEqual(again["udid"] as? String, "new1")
        XCTAssertEqual(other["udid"] as? String, "new2")
        XCTAssertEqual(fake.commands.filter { $0.first == "create" }, [
            ["create", "SimPilot a", "t.17", iosRuntime],
            ["create", "SimPilot b", "t.air", iosRuntime],
        ])
    }

    func testAnotherOwnersSimulatorIsOffLimitsUnlessForced() async throws {
        _ = await cli("a").run(["claim", "--device", "user"])
        let refused = await cli("b").run(["open-url", "x://y", "--device", "user"])
        let taken = await cli("b").run(["claim", "--device", "user"])
        XCTAssertEqual(refused.status, 1)
        XCTAssertEqual(taken.status, 1)
        XCTAssertFalse(fake.commands.contains { $0.first == "openurl" })

        let forced = await cli("b").run(["open-url", "x://y", "--device", "user", "--force"])
        XCTAssertEqual(forced.status, 0)
    }

    func testWithoutAClaimNothingHappensToAnyBootedSimulator() async throws {
        let output = await cli("a").run(["terminate", "--bundle", "com.x"])
        XCTAssertEqual(output.status, 1)
        XCTAssertEqual(fake.commands.map(\.first), ["list"])
    }

    func testTheLatestClaimIsTheOneCommandsActOn() async throws {
        _ = await cli("a").run(["claim"])
        _ = await cli("a").run(["claim", "--device", "user"])
        _ = await cli("a").run(["open-url", "x://y"])
        XCTAssertEqual(fake.commands.last, ["openurl", "user", "x://y"])
    }

    func testReleaseDeletesOnlyWhatSimPilotCreated() async throws {
        _ = await cli("a").run(["claim"])
        _ = await cli("b").run(["claim", "--device", "user"])
        _ = await cli("b").run(["release"])
        XCTAssertEqual(destructive, [], "a claimed simulator of yours is never deleted")
        XCTAssertNotNil(mac.devices["user"])

        _ = await cli("a").run(["release"])
        XCTAssertEqual(destructive, [["shutdown", "new1"], ["delete", "new1"]])
        XCTAssertEqual(try registry.claims(), [])
    }

    func testARenamedTemporarySimulatorIsKept() async throws {
        _ = await cli("a").run(["claim"])
        mac.devices["new1"]?.name = "Mine now"
        _ = await cli("a").run(["release"])
        XCTAssertEqual(destructive, [])
    }

    func testGarbageCollectionTakesIdleClaimsOnly() async throws {
        _ = await cli("a").run(["claim"])
        _ = await cli("b", later: Claim.lifetime).run(["claim"])
        let result = try json(await cli("c", later: Claim.lifetime + 60).run(["gc"]))
        XCTAssertEqual(result["released"] as? [String], ["new1"])
        XCTAssertNil(mac.devices["new1"])
        XCTAssertNotNil(mac.devices["new2"])
        XCTAssertNotNil(mac.devices["user"])
    }

    func testAGoneWorktreeMakesAClaimStale() {
        let claim = Claim(udid: "u", owner: "/w/brushlock/pr76", temporary: true, lastUsed: Date())
        XCTAssertTrue(claim.isStale(now: Date(), pathExists: { _ in false }))
        XCTAssertFalse(claim.isStale(now: Date(), pathExists: { _ in true }))
        XCTAssertEqual(claim.ownerLabel, "brushlock/pr76")
    }

    func testOwnerIsTheWorktreeRoot() throws {
        let nested = folder.appendingPathComponent("repo/Sources/App")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("repo/.git"))
        XCTAssertEqual(Owner.resolve(environment: [:], directory: nested),
                       folder.appendingPathComponent("repo").standardizedFileURL.path)
        XCTAssertEqual(Owner.resolve(environment: ["SIMPILOT_OWNER": "qa"], directory: nested), "qa")
    }

    func testParallelClaimsNeverShareASimulator() async throws {
        let udids = await withTaskGroup(of: String?.self) { group in
            for owner in ["a", "b", "c", "d", "e"] {
                let cli = cli(owner)
                group.addTask {
                    let output = await cli.run(["claim", "--no-boot"])
                    let value = try? JSONSerialization.jsonObject(with: Data(output.json.utf8)) as? [String: Any]
                    return value?["udid"] as? String
                }
            }
            return await group.reduce(into: Set<String>()) { if let udid = $1 { $0.insert(udid) } }
        }
        XCTAssertEqual(udids.count, 5)
        XCTAssertEqual(try registry.claims().count, 5)
    }

    func testShotsCoversEveryCombinationAndPutsThingsBack() async throws {
        _ = await cli("a").run(["claim"])
        let result = try json(await cli("a").run(
            ["shots", "--bundle", "com.x", "--out", "shots", "--sizes", "standard,max"]))
        let files = try XCTUnwrap(result["files"] as? [String])
        XCTAssertEqual(files.count, 8)
        XCTAssertEqual(URL(fileURLWithPath: files[0]).lastPathComponent, "en-US_light_standard.png")
        XCTAssertEqual(Array(fake.commands.suffix(3)), [
            ["ui", "new1", "appearance", "light"],
            ["ui", "new1", "content_size", "large"],
            ["status_bar", "new1", "clear"],
        ])
    }

    func testPrivacyAndUsageErrors() async throws {
        _ = await cli("a").run(["claim"])
        _ = await cli("a").run(["privacy", "grant", "photos", "--bundle", "com.x"])
        XCTAssertEqual(fake.commands.last, ["privacy", "new1", "grant", "photos", "com.x"])

        let before = fake.commands.count
        for bad in [["privacy", "grant", "camera", "--bundle", "com.x"], ["launch"], ["bogus"],
                    ["ui", "--appearance", "blue"], ["claim", "--devcie", "x"], ["screenshot"]] {
            let status = await cli("a").run(bad).status
            XCTAssertEqual(status, 64, bad.joined(separator: " "))
        }
        XCTAssertEqual(fake.commands.count, before, "a mistyped command runs nothing")
    }
}

@MainActor
final class ClaimsInTheAppTests: XCTestCase {
    func testReleasingATemporarySimulatorAsksFirst() async throws {
        let folder = try temporaryDirectory(for: self)
        let registry = ClaimRegistry(file: folder.appendingPathComponent("claims.json"))
        try await registry.update {
            $0.append(Claim(udid: "tmp", owner: "agent", temporary: true, lastUsed: .distantPast))
        }
        let fake = FakeSimctl()
        let list = Data(#"{"devices":{"\#(iosRuntime)":[{"udid":"tmp","name":"SimPilot agent","state":"Shutdown","isAvailable":true}]}}"#.utf8)
        fake.handler = { $0.first == "list" ? list : Data() }
        let model = AppModel(
            simctl: fake, presetStore: PresetStore(file: folder.appendingPathComponent("p.json")),
            platform: Platform(copyImage: { _ in }, saveImage: { _ in false }, openFolder: { _ in }, showSimulatorApp: {}),
            registry: registry)

        await model.refresh()
        XCTAssertEqual(model.staleClaims.map(\.udid), ["tmp"])
        model.requestCleanUp()
        XCTAssertFalse(fake.commands.contains(["delete", "tmp"]))
        await model.confirm()
        XCTAssertTrue(fake.commands.contains(["delete", "tmp"]))
        XCTAssertEqual(model.claims, [])
    }

    func testInstallingTheCommandLeavesForeignFilesAlone() throws {
        let folder = try temporaryDirectory(for: self)
        let tool = folder.appendingPathComponent("app/simpilot")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let link = folder.appendingPathComponent("bin/simpilot")

        try CommandLineTool.install(tool, at: link)
        try CommandLineTool.install(tool, at: link)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), tool.path)

        try FileManager.default.removeItem(at: link)
        try Data("mine".utf8).write(to: link)
        XCTAssertThrowsError(try CommandLineTool.install(tool, at: link))
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "mine")
    }
}
