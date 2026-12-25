import XCTest

@MainActor
final class AppModelTests: XCTestCase {
    private let fake = FakeSimctl()
    private var copied: [Data] = []
    private var opened: [URL] = []

    private func makeModel(devices: [(udid: String, state: String, available: Bool)]) throws -> AppModel {
        let list = deviceListJSON(devices)
        fake.handler = { arguments in
            switch arguments.first {
            case "list": return list
            case "listapps": return appListPlist
            case "ui": return Data((arguments[2] == "appearance" ? "dark\n" : "large\n").utf8)
            case "get_app_container": return Data("/tmp/container\n".utf8)
            case "spawn": return Data("{ key = value; }".utf8)
            case "io":
                try Data("png".utf8).write(to: URL(fileURLWithPath: arguments[4]))
                return Data()
            default: return Data()
            }
        }
        let file = try temporaryDirectory(for: self).appendingPathComponent("presets.json")
        return AppModel(simctl: fake, presetStore: PresetStore(file: file), platform: Platform(
            copyImage: { [unowned self] in copied.append($0) },
            saveImage: { _ in false },
            openFolder: { [unowned self] in opened.append($0) },
            showSimulatorApp: {}))
    }

    private var changes: [[String]] {
        fake.commands.filter { !["list", "listapps", "ui"].contains($0.first) }
    }

    func testRefreshSelectsTheBootedDeviceAndItsFirstApp() async throws {
        let model = try makeModel(devices: [("a", "Shutdown", true), ("b", "Booted", true), ("x", "Shutdown", false)])
        await model.refresh()
        XCTAssertEqual(model.iosDevices.map(\.udid), ["a", "b"])
        XCTAssertEqual(model.selectedUDID, "b")
        XCTAssertEqual(model.selectedBundleIdentifier, "com.example.alpha")
        XCTAssertEqual(model.appearance, .dark)
        XCTAssertEqual(model.contentSize, .standard)
    }

    func testShutdownDeviceShowsNoAppsAndRunsNothingOnThem() async throws {
        let model = try makeModel(devices: [("a", "Shutdown", true)])
        await model.refresh()
        await model.cleanStatusBar()
        await model.openDataContainer()
        model.requestKeychainReset()
        model.requestUninstall()
        XCTAssertEqual(model.apps, [])
        XCTAssertNil(model.confirmation)
        XCTAssertEqual(changes, [])
    }

    func testDestructiveActionsWaitForConfirmationAndKeepTheirTarget() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        model.requestUninstall()
        model.selectApp("com.example.zeta")
        XCTAssertEqual(changes, [])
        await model.confirm()
        XCTAssertEqual(changes, [["uninstall", "b", "com.example.alpha"]])
        XCTAssertNil(model.confirmation)
    }

    func testDeletingAKeyTerminatesTheAppFirst() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        await model.showDefaults()
        await model.showDefaults()
        XCTAssertEqual(changes.filter { $0.first == "spawn" }.count, 1)
        XCTAssertEqual(model.defaultsEntries.map(\.key), ["key"])

        await model.deleteDefaultsKey("key")
        let plist = "/tmp/container/Library/Preferences/com.example.alpha.plist"
        let afterTerminate = changes.drop { $0.first != "terminate" }
        XCTAssertEqual(Array(afterTerminate.prefix(3)), [
            ["terminate", "b", "com.example.alpha"],
            ["get_app_container", "b", "com.example.alpha", "data"],
            ["spawn", "b", "defaults", "delete", plist, "key"],
        ])
    }

    func testPreferencesLoadEvenIfAskedBeforeTheDeviceIsRead() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.showDefaults()
        XCTAssertEqual(model.defaultsEntries, [])
        await model.refresh()
        XCTAssertEqual(model.defaultsEntries.map(\.key), ["key"])
    }

    func testSelectionFollowsASimulatorBootedElsewhere() async throws {
        let model = try makeModel(devices: [("a", "Shutdown", true), ("b", "Shutdown", true)])
        await model.refresh()
        XCTAssertEqual(model.selectedUDID, "a")
        let later = deviceListJSON([("a", "Shutdown", true), ("b", "Booted", true)])
        fake.handler = { $0.first == "list" ? later : Data("{}".utf8) }
        await model.refresh()
        XCTAssertEqual(model.selectedUDID, "b")
        await model.selectDevice("a")
        await model.refresh()
        XCTAssertEqual(model.selectedUDID, "a", "a shut down simulator picked by hand stays picked")
    }

    func testFollowsTheWindowTheUserIsOn() async throws {
        let model = try makeModel(devices: [("a", "Booted", true), ("b", "Booted", true)])
        await model.refresh()
        await model.follow(windowTitle: "b – iOS 26.2")
        XCTAssertEqual(model.selectedUDID, "b")
        await model.selectDevice("a")
        await model.follow(windowTitle: "b – iOS 26.2")
        XCTAssertEqual(model.selectedUDID, "a", "the same window doesn't undo a choice made by hand")
        await model.follow(windowTitle: "a")
        await model.follow(windowTitle: "b")
        XCTAssertEqual(model.selectedUDID, "b")
    }

    func testBadInputNeverReachesSimctl() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        await model.open(link: "no scheme")
        XCTAssertEqual(model.notice?.isError, true)
        await model.sendPush("{}")
        XCTAssertEqual(model.notice?.isError, true)
        XCTAssertEqual(changes, [])
    }

    func testScreenshotIsCopiedAndTheTemporaryFileRemoved() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        await model.copyScreenshot()
        XCTAssertEqual(copied, [Data("png".utf8)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(changes.first?.last)))
    }

    func testOpensTheDataContainer() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        await model.openDataContainer()
        XCTAssertEqual(opened.map(\.path), ["/tmp/container"])
    }

    func testFavoritesAreKeptPerApp() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        model.save(DeepLink(name: "Home", url: "x://home"))
        model.selectApp("com.example.zeta")
        XCTAssertEqual(model.presets.deepLinks, [])
        model.selectApp("com.example.alpha")
        XCTAssertEqual(model.presets.deepLinks.count, 1)
    }

    func testDeletingUnavailableSimulatorsAsksFirst() async throws {
        let model = try makeModel(devices: [("a", "Shutdown", true), ("x", "Shutdown", false)])
        await model.refresh()
        model.requestDeleteUnavailable()
        XCTAssertEqual(changes, [])
        await model.confirm()
        XCTAssertEqual(changes, [["delete", "unavailable"]])
    }
}
