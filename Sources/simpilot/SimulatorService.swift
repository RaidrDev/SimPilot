import Foundation

/// One method per thing SimPilot does with a simulator.
struct SimulatorService: Sendable {
    let simctl: SimctlExecuting

    // MARK: Devices and apps

    func devices() async throws -> [SimDevice] {
        try SimctlParser.devices(from: await simctl.run(["list", "-j", "devices"]))
    }

    func userApps(on udid: String) async throws -> [SimApp] {
        try SimctlParser.userApps(from: await simctl.run(["listapps", udid]))
    }

    /// Boots the device and returns once it has finished booting.
    func boot(_ udid: String) async throws {
        try await simctl.run(["bootstatus", udid, "-b"])
    }

    func shutdown(_ udid: String) async throws {
        try await simctl.run(["shutdown", udid])
    }

    /// The identifier of the model called `name` on the newest iOS runtime.
    func deviceType(named name: String) async throws -> String? {
        try SimctlParser.runtimes(from: await simctl.run(["list", "-j", "runtimes"])).first?
            .deviceTypes.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.identifier
    }

    /// Creates an iPhone on the newest iOS runtime; `deviceType` picks another model by name.
    func create(name: String, deviceType: String?) async throws -> SimDevice {
        let runtimes = try SimctlParser.runtimes(from: await simctl.run(["list", "-j", "runtimes"]))
        guard let runtime = runtimes.first else {
            throw ClaimError(message: "No iOS Simulator runtime is installed.")
        }
        let type = if let deviceType {
            runtime.deviceTypes.first { $0.name.caseInsensitiveCompare(deviceType) == .orderedSame }
        } else {
            runtime.deviceTypes.first { $0.name.hasPrefix("iPhone") }
        }
        guard let type else {
            throw ClaimError(message: "No device type called “\(deviceType ?? "iPhone")” for \(runtime.identifier).")
        }
        let udid = try await text(["create", name, type.identifier, runtime.identifier])
        return SimDevice(udid: udid, name: name, runtimeIdentifier: runtime.identifier,
                         state: "Shutdown", isAvailable: true, diskSize: 0, deviceType: type.identifier)
    }

    /// A new simulator covers the screen with keyboard tutorials the first time it types.
    func silenceKeyboardTips(on udid: String) async {
        let tips = [
            ("com.apple.keyboard.preferences", "DidShowContinuousPathIntroduction"),
            ("com.apple.keyboard.preferences", "DidShowInlineCompletionEducationTip"),
            ("com.apple.keyboard.preferences", "MultilingualKeyboardTip"),
            ("com.apple.keyboard.preferences", "MultilingualSettingTip"),
            ("com.apple.keyboard.preferences", "KeyboardDidShowProductivityTutorial"),
            ("com.apple.keyboard.preferences", "DidShowGestureKeyboardIntroduction"),
            ("com.apple.Preferences", "DidShowContinuousPathIntroduction"),
            ("com.apple.Preferences", "UIKeyboardDidShowInternationalInfoIntroduction"),
        ]
        for (domain, key) in tips {
            _ = try? await simctl.run(["spawn", udid, "defaults", "write", domain, key, "-bool", "true"])
        }
    }

    /// Stops iOS offering to save passwords: the sheet shows up over the app a moment after a
    /// login, in the middle of whatever comes next.
    func silencePasswordPrompts(on udid: String) async {
        guard let data = try? await simctl.run(["getenv", udid, "HOME"]) else { return }
        let home = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !home.isEmpty else { return }
        let profiles = URL(fileURLWithPath: home).appendingPathComponent("Library/UserConfigurationProfiles")
        for name in ["EffectiveUserSettings.plist", "UserSettings.plist", "PublicInfo/PublicEffectiveUserSettings.plist"] {
            let file = profiles.appendingPathComponent(name)
            guard let settings = NSMutableDictionary(contentsOf: file) else { continue }
            let restricted = (settings["restrictedBool"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary
                ?? NSMutableDictionary()
            restricted["allowPasswordAutoFill"] = ["value": false]
            settings["restrictedBool"] = restricted
            settings.write(to: file, atomically: true)
        }
        // The service that holds these reads them again when it next starts. It is killed, not
        // stopped: on a clean exit it writes back what it had in memory.
        _ = try? await simctl.run(
            ["spawn", udid, "launchctl", "kill", "SIGKILL", "system/com.apple.managedconfiguration.profiled"])
    }

    /// Back to just installed: without data, settings or granted permissions. The keychain stays.
    func reinstall(_ bundle: String, on udid: String) async throws {
        let data = try await simctl.run(["get_app_container", udid, bundle, "app"])
        let installed = URL(fileURLWithPath: String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("simpilot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent(installed.lastPathComponent)
        try FileManager.default.copyItem(at: installed, to: copy)
        await terminate(bundle, on: udid)
        try await uninstall(bundle, on: udid)
        try await install(copy, on: udid)
    }

    func install(_ appBundle: URL, on udid: String) async throws {
        try await simctl.run(["install", udid, appBundle.path])
    }

    /// Some changes terminate the app.
    func privacy(
        _ action: PrivacyAction, _ service: PrivacyService, of bundleIdentifier: String, on udid: String
    ) async throws {
        try await simctl.run(["privacy", udid, action.rawValue, service.rawValue, bundleIdentifier])
    }

    // MARK: QA

    func appearance(of udid: String) async throws -> Appearance? {
        Appearance(rawValue: try await text(["ui", udid, "appearance"]))
    }

    func setAppearance(_ appearance: Appearance, on udid: String) async throws {
        try await simctl.run(["ui", udid, "appearance", appearance.rawValue])
    }

    func contentSize(of udid: String) async throws -> ContentSizePreset? {
        ContentSizePreset(rawValue: try await text(["ui", udid, "content_size"]))
    }

    func setContentSize(_ size: ContentSizePreset, on udid: String) async throws {
        try await simctl.run(["ui", udid, "content_size", size.rawValue])
    }

    /// The language only applies to this launch; the simulator's own settings are left alone.
    func relaunch(_ bundleIdentifier: String, on udid: String, language: AppLanguage) async throws {
        try await simctl.run(
            ["launch", "--terminate-running-process", udid, bundleIdentifier] + language.launchArguments)
    }

    func launch(_ bundleIdentifier: String, on udid: String) async throws {
        try await simctl.run(["launch", udid, bundleIdentifier])
    }

    /// Like `terminate`, but reports failures: the user asked for it.
    func stop(_ bundleIdentifier: String, on udid: String) async throws {
        try await simctl.run(["terminate", udid, bundleIdentifier])
    }

    func cleanStatusBar(on udid: String) async throws {
        try await simctl.run([
            "status_bar", udid, "override",
            "--time", "9:41",
            "--dataNetwork", "wifi",
            "--wifiMode", "active", "--wifiBars", "3",
            "--cellularMode", "active", "--cellularBars", "4",
            "--batteryState", "charged", "--batteryLevel", "100",
        ])
    }

    func restoreStatusBar(on udid: String) async throws {
        try await simctl.run(["status_bar", udid, "clear"])
    }

    // MARK: Sandbox

    func dataContainer(of bundleIdentifier: String, on udid: String) async throws -> URL {
        let path = try await text(["get_app_container", udid, bundleIdentifier, "data"])
        guard path.hasPrefix("/") else {
            throw SimctlError(arguments: ["get_app_container"], status: 0, message: path)
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func uninstall(_ bundleIdentifier: String, on udid: String) async throws {
        try await simctl.run(["uninstall", udid, bundleIdentifier])
    }

    /// Fails quietly: the app not running is the normal case.
    func terminate(_ bundleIdentifier: String, on udid: String) async {
        _ = try? await simctl.run(["terminate", udid, bundleIdentifier])
    }

    // MARK: Quick tests

    func open(_ url: URL, on udid: String) async throws {
        try await simctl.run(["openurl", udid, url.absoluteString])
    }

    func push(_ payload: Data, to bundleIdentifier: String, on udid: String) async throws {
        try await simctl.run(["push", udid, bundleIdentifier, "-"], input: payload)
    }

    func screenshot(of udid: String, to file: URL) async throws {
        try await simctl.run(["io", udid, "screenshot", "--type=png", file.path])
    }

    // MARK: Cleanup

    /// Re-reads the device list first, so a simulator booted in the meantime survives.
    func delete(_ udid: String) async throws {
        guard let device = try await devices().first(where: { $0.udid == udid }),
              device.isShutdown
        else { throw UIError(message: "Only a shut down simulator can be deleted.") }
        try await simctl.run(["delete", udid])
    }

    private func text(_ arguments: [String]) async throws -> String {
        String(decoding: try await simctl.run(arguments), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
