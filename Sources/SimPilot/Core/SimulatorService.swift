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

    /// Resets the keychain of the whole simulator: simctl has no per-app reset.
    func resetKeychain(on udid: String) async throws {
        try await simctl.run(["keychain", udid, "reset"])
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

    /// Deletes those of `udids` that are still unavailable.
    func deleteUnavailable(_ udids: [String]) async throws {
        let targets = DiskCleanup.unavailable(in: try await devices()).map(\.udid).filter(udids.contains)
        guard !targets.isEmpty else { return }
        try await simctl.run(["delete"] + targets)
    }

    /// Re-reads the device list first, so a simulator booted since the panel was drawn survives.
    func delete(_ udid: String) async throws {
        guard let device = try await devices().first(where: { $0.udid == udid }),
              DiskCleanup.canDelete(device)
        else { throw DiskCleanup.NotShutdownError() }
        try await simctl.run(["delete", udid])
    }

    private func text(_ arguments: [String]) async throws -> String {
        String(decoding: try await simctl.run(arguments), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
