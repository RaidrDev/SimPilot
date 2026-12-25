import XCTest

private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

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

        model.requestDeleteDefaultsKey("key")
        XCTAssertFalse(changes.contains { $0.first == "terminate" }, "asks first")
        XCTAssertEqual(model.confirmation?.isInEditor, true)
        XCTAssertEqual(model.confirmation?.message.contains("Alpha App on b"), true)
        await model.confirm()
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
        XCTAssertEqual(changes, [["delete", "x"]])
    }

    func testDeletingUnavailableSimulatorsOnlyTouchesTheListedOnes() async throws {
        let model = try makeModel(devices: [("a", "Shutdown", true), ("x", "Shutdown", false)])
        await model.refresh()
        model.requestDeleteUnavailable()
        XCTAssertEqual(model.confirmation?.details, ["x · iOS 26.2"])
        answer(list: deviceListJSON([("a", "Shutdown", false), ("x", "Shutdown", false)]))
        await model.confirm()
        XCTAssertEqual(changes, [["delete", "x"]])
    }

    /// Changes what `list` answers, keeping the rest of the script.
    private func answer(list: Data) {
        let previous = fake.handler
        fake.handler = { $0.first == "list" ? list : try await previous($0) }
    }

    func testShuttingDownAsksFirstNamingSimulatorAndApp() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        model.requestShutdown()
        XCTAssertEqual(changes, [])
        XCTAssertEqual(model.confirmation?.title.contains("b"), true)
        XCTAssertEqual(model.confirmation?.message.contains("Alpha App"), true)
        await model.confirm()
        XCTAssertEqual(changes, [["shutdown", "b"]])
    }

    func testAFailedCommandReadsTheStateAgain() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        // It shuts the simulator down, but times out before saying so.
        let after = deviceListJSON([("b", "Shutdown", true)])
        let previous = fake.handler
        fake.handler = { [fake] arguments in
            if arguments.first == "shutdown" {
                throw SimctlError(arguments: arguments, status: -1, message: "stopped")
            }
            if arguments.first == "list", fake.commands.contains(["shutdown", "b"]) { return after }
            return try await previous(arguments)
        }
        model.requestShutdown()
        await model.confirm()
        XCTAssertNil(model.bootedDevice)
        XCTAssertEqual(model.apps, [])
        XCTAssertEqual(model.notice, Notice(text: "stopped", isError: true))
    }

    func testWithoutWindowTitlesTheSimulatorHasToBeChosen() async throws {
        let model = try makeModel(devices: [("a", "Booted", true), ("b", "Booted", true)])
        model.canReadWindowTitles = false
        await model.refresh()
        model.requestShutdown()
        model.requestUninstall()
        model.requestKeychainReset()
        XCTAssertNil(model.confirmation)
        XCTAssertEqual(model.notice?.isError, true)
        // Choosing the one already selected counts.
        await model.pickDevice("a")
        model.requestUninstall()
        XCTAssertNotNil(model.confirmation)
    }

    /// Holds `ui … appearance <value>` until the returned closure is called, so the model stays busy.
    private func makeBusy(_ model: AppModel) async -> () async -> Void {
        let gate = Gate()
        let previous = fake.handler
        fake.handler = { arguments in
            if arguments.count == 4 { await gate.wait() }
            return try await previous(arguments)
        }
        let task = Task { await model.setAppearance(.light) }
        while !model.isBusy { await Task.yield() }
        return {
            await gate.open()
            await task.value
        }
    }

    func testAConfirmationAcceptedWhileBusyIsNotLost() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        model.requestUninstall()
        let finish = await makeBusy(model)
        await model.confirm()
        XCTAssertNotNil(model.confirmation)
        await finish()
        await model.confirm()
        XCTAssertTrue(changes.contains(["uninstall", "b", "com.example.alpha"]))
    }

    func testSwitchingSimulatorsWhileBusyStillLoadsItsApps() async throws {
        let model = try makeModel(devices: [("a", "Booted", true), ("b", "Booted", true)])
        await model.refresh()
        model.selectApp("com.example.zeta")
        let finish = await makeBusy(model)
        await model.selectDevice("b")
        await finish()
        XCTAssertEqual(model.selectedUDID, "b")
        XCTAssertEqual(model.apps.count, 2)
        XCTAssertEqual(model.selectedBundleIdentifier, "com.example.zeta", "the same app stays selected")
        XCTAssertEqual(model.defaultsTitle, "Zeta — b · iOS 26.2")
    }

    func testEditorLoadsTheAppThatGetsSelected() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        await model.showDefaults()
        await model.selectApp("com.example.zeta")?.value
        XCTAssertEqual(model.defaultsEntries.map(\.key), ["key"])
    }

    func testReopeningTheEditorReadsAgain() async throws {
        let model = try makeModel(devices: [("b", "Booted", true)])
        await model.refresh()
        await model.showDefaults()
        model.hideDefaults()
        let previous = fake.handler
        fake.handler = { $0.first == "spawn" ? Data("{ later = 1; }".utf8) : try await previous($0) }
        await model.showDefaults()
        XCTAssertEqual(model.defaultsEntries.map(\.key), ["later"])
    }
}
