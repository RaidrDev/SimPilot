import Foundation
import Observation

/// The Mac-side effects the model needs, injected so tests leave the real Mac alone.
struct Platform {
    var copyImage: @MainActor (Data) -> Void
    /// Returns false when the user cancels.
    var saveImage: @MainActor (Data) async throws -> Bool
    var openFolder: @MainActor (URL) -> Void
    var showSimulatorApp: @MainActor () -> Void
}

struct Notice: Equatable {
    var text: String
    var isError = false
}

/// A destructive action waiting for the user to confirm it. Its action holds the
/// device and app it was asked about, whatever gets selected afterwards.
struct Confirmation: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    /// What it affects, one per line, when there can be many.
    var details: [String] = []
    let button: String
    /// Asked from the UserDefaults editor, so it appears there and not in the side window.
    var isInEditor = false
    let action: @MainActor () async -> Void
}

@MainActor
@Observable
final class AppModel {
    private(set) var devices: [SimDevice] = []
    private(set) var apps: [SimApp] = []
    private(set) var selectedUDID: String?
    private(set) var selectedBundleIdentifier: String?
    private(set) var appearance: Appearance?
    private(set) var contentSize: ContentSizePreset?
    private(set) var defaultsEntries: [DefaultsEntry] = []
    private(set) var isBusy = false
    /// The `udid/bundle id` whose preferences were last asked for.
    private var defaultsRequest: String?
    private var bootedUDIDs: Set<String> = []
    private var followedTitle: String?
    private var showsDefaults = false
    /// The app to stay on when the selected simulator changes.
    private var preferredBundleIdentifier: String?
    /// The simulator changed while something else was running, so it still has to be read.
    private var needsDeviceLoad = false
    /// Chosen in the simulator menu, not by SimPilot.
    private var pickedUDID: String?
    /// False without the Accessibility permission: the Simulator window in front is unknown then.
    var canReadWindowTitles = true
    var notice: Notice?
    var confirmation: Confirmation?
    private(set) var presetStore: PresetStore

    let service: SimulatorService
    private let defaultsStore: UserDefaultsStore
    private let platform: Platform

    init(simctl: SimctlExecuting, presetStore: PresetStore, platform: Platform) {
        service = SimulatorService(simctl: simctl)
        defaultsStore = UserDefaultsStore(simctl: simctl)
        self.presetStore = presetStore
        self.platform = platform
    }

    // MARK: Selection

    /// What the device picker offers: usable iOS simulators.
    var iosDevices: [SimDevice] { devices.filter { $0.isIOS && $0.isAvailable } }
    var selectedDevice: SimDevice? { devices.first { $0.udid == selectedUDID } }
    var selectedApp: SimApp? { apps.first { $0.bundleIdentifier == selectedBundleIdentifier } }
    var bootedDevice: SimDevice? { selectedDevice.flatMap { $0.isBooted ? $0 : nil } }
    /// Says whose preferences the editor shows: the selection follows the Simulator window.
    var defaultsTitle: String {
        let device = selectedDevice.map { "\($0.name) · \($0.runtimeName)" }
        return [selectedApp?.name, device].compactMap { $0 }.joined(separator: " — ")
    }
    var presets: AppPresets { selectedBundleIdentifier.map(presetStore.presets(for:)) ?? AppPresets() }

    func refresh() async {
        await perform(keepingNotice: true) { try await self.reload() }
    }

    /// The simulator menu: unlike `selectDevice`, it counts as the user's own choice.
    func pickDevice(_ udid: String) async {
        pickedUDID = udid
        await selectDevice(udid)
    }

    func selectDevice(_ udid: String) async {
        guard udid != selectedUDID else { return }
        selectedUDID = udid
        clearDeviceState()
        if isBusy {
            needsDeviceLoad = true
        } else {
            await perform { try await self.loadSelectedDevice() }
        }
    }

    /// Selects the simulator whose window the user is on. Only a change of window moves the
    /// selection, so a device picked by hand in the panel stays picked.
    func follow(windowTitle title: String) async {
        guard title != followedTitle, !isBusy else { return }
        followedTitle = title
        // It may have booted since the list was read.
        if SimulatorWindowTitle.device(for: title, in: iosDevices) == nil { await refresh() }
        if let device = SimulatorWindowTitle.device(for: title, in: iosDevices) {
            await selectDevice(device.udid)
        }
    }

    /// Returns the load of its preferences, when the editor is open.
    @discardableResult
    func selectApp(_ bundleIdentifier: String?) -> Task<Void, Never>? {
        preferredBundleIdentifier = bundleIdentifier
        setApp(bundleIdentifier)
        guard showsDefaults else { return nil }
        return Task { await loadDefaultsIfNeeded() }
    }

    private func setApp(_ bundleIdentifier: String?) {
        guard bundleIdentifier != selectedBundleIdentifier else { return }
        selectedBundleIdentifier = bundleIdentifier
        defaultsEntries = []
        defaultsRequest = nil
    }

    private func reload() async throws {
        devices = try await service.devices()
        let booted = iosDevices.filter(\.isBooted)
        let justBooted = booted.filter { !bootedUDIDs.contains($0.udid) }
        let wentAway = selectedUDID.map { bootedUDIDs.contains($0) && bootedDevice == nil } ?? false
        // A choice made among other simulators says nothing about these.
        if bootedUDIDs != Set(booted.map(\.udid)) { pickedUDID = nil }
        bootedUDIDs = Set(booted.map(\.udid))
        if !iosDevices.contains(where: { $0.udid == selectedUDID }) {
            selectedUDID = (booted.first ?? iosDevices.first)?.udid
            clearDeviceState()
        } else if bootedDevice == nil, let next = justBooted.first ?? (wentAway ? booted.first : nil) {
            // Follow what is running: a simulator booted from Xcode shouldn't need picking.
            selectedUDID = next.udid
            clearDeviceState()
        }
        try await loadSelectedDevice()
    }

    private func clearDeviceState() {
        apps = []
        appearance = nil
        contentSize = nil
        setApp(nil)
    }

    private func loadSelectedDevice() async throws {
        guard let device = bootedDevice else { return clearDeviceState() }
        let apps = try await service.userApps(on: device.udid)
        // Older runtimes don't answer these; that must not hide the apps.
        let appearance = try? await service.appearance(of: device.udid)
        let contentSize = try? await service.contentSize(of: device.udid)
        guard device.udid == selectedUDID else { return }
        self.apps = apps
        self.appearance = appearance
        self.contentSize = contentSize
        if !apps.contains(where: { $0.bundleIdentifier == selectedBundleIdentifier }) {
            let preferred = apps.first { $0.bundleIdentifier == preferredBundleIdentifier }
            setApp((preferred ?? apps.first)?.bundleIdentifier)
        }
    }

    // MARK: Running actions

    /// One action at a time; its failure ends up in the panel.
    private func perform(
        _ success: String? = nil, keepingNotice: Bool = false, _ work: () async throws -> Void
    ) async {
        guard !isBusy else { return }
        isBusy = true
        if !keepingNotice { notice = nil }
        do {
            try await work()
            if let success { notice = Notice(text: success) }
        } catch {
            notice = Notice(text: error.localizedDescription, isError: true)
            // A command that failed or timed out may have done part of its work. The first
            // error stays on screen, whatever this read says.
            if error is SimctlError { try? await reload() }
        }
        while needsDeviceLoad {
            needsDeviceLoad = false
            do {
                try await loadSelectedDevice()
            } catch {
                notice = Notice(text: error.localizedDescription, isError: true)
            }
        }
        isBusy = false
        // The work may have changed the selected app while its preferences are on screen.
        if showsDefaults { await loadDefaultsIfNeeded() }
    }

    private func onDevice(_ success: String? = nil, _ work: (String) async throws -> Void) async {
        guard let udid = bootedDevice?.udid else { return }
        await perform(success) { try await work(udid) }
    }

    private func onApp(_ success: String? = nil, _ work: (String, String) async throws -> Void) async {
        guard let udid = bootedDevice?.udid, let app = selectedApp?.bundleIdentifier else { return }
        await perform(success) { try await work(udid, app) }
    }

    // MARK: Devices

    func boot() async {
        guard let udid = selectedUDID else { return }
        await perform {
            try await self.service.boot(udid)
            self.platform.showSimulatorApp()
            try await self.reload()
        }
    }

    func requestShutdown() {
        guard let device = bootedDevice, isUnambiguous(device) else { return }
        let message = if let app = selectedApp {
            String(localized: "\(app.name) and everything else running on \(device.name) will close.")
        } else {
            String(localized: "Everything running on \(device.name) will close.")
        }
        confirmation = Confirmation(
            title: String(localized: "Shut down \(device.name)?"),
            message: message,
            button: String(localized: "Shut Down")
        ) { [self] in
            await perform {
                try await service.shutdown(device.udid)
                try await reload()
            }
        }
    }

    /// Without window titles and with several simulators booted, the selected one may not be
    /// the one in front: the user has to have chosen it.
    private func isUnambiguous(_ device: SimDevice) -> Bool {
        if canReadWindowTitles || pickedUDID == device.udid || iosDevices.filter(\.isBooted).count < 2 {
            return true
        }
        notice = Notice(
            text: String(localized: "Several simulators are booted. Choose one in the simulator menu first."),
            isError: true)
        return false
    }

    // MARK: QA

    func setAppearance(_ value: Appearance) async {
        await onDevice { udid in
            try await service.setAppearance(value, on: udid)
            appearance = value
        }
    }

    func setContentSize(_ value: ContentSizePreset) async {
        await onDevice { udid in
            try await service.setContentSize(value, on: udid)
            contentSize = value
        }
    }

    func relaunch(language: AppLanguage) async {
        await onApp(String(localized: "App relaunched in \(language.tag).")) { udid, app in
            try await service.relaunch(app, on: udid, language: language)
        }
    }

    func launch() async {
        await onApp { udid, app in try await service.launch(app, on: udid) }
    }

    func terminate() async {
        await onApp { udid, app in try await service.stop(app, on: udid) }
    }

    func cleanStatusBar() async {
        await onDevice(String(localized: "Status bar ready for screenshots.")) { udid in
            try await service.cleanStatusBar(on: udid)
        }
    }

    func restoreStatusBar() async {
        await onDevice(String(localized: "Status bar restored.")) { udid in
            try await service.restoreStatusBar(on: udid)
        }
    }

    // MARK: Sandbox

    func openDataContainer() async {
        await onApp { udid, app in
            platform.openFolder(try await service.dataContainer(of: app, on: udid))
        }
    }

    func loadDefaults() async {
        await onApp { udid, app in
            try await reloadDefaults(udid: udid, app: app)
        }
    }

    /// While the preferences are on screen, they load for whichever app gets selected.
    func showDefaults() async {
        showsDefaults = true
        await loadDefaultsIfNeeded()
    }

    func hideDefaults() {
        showsDefaults = false
        // Read again on reopening: the app may have written since.
        defaultsRequest = nil
        defaultsEntries = []
        if confirmation?.isInEditor == true { confirmation = nil }
    }

    /// Loads once per app, so an app without keys or a failing read isn't retried in a loop.
    private func loadDefaultsIfNeeded() async {
        guard !isBusy, let udid = bootedDevice?.udid, let app = selectedBundleIdentifier,
              defaultsRequest != "\(udid)/\(app)"
        else { return }
        defaultsRequest = "\(udid)/\(app)"
        await perform(keepingNotice: true) {
            try await reloadDefaults(udid: udid, app: app)
        }
    }

    /// Closes the app first, so it can't write the key back from memory.
    func requestDeleteDefaultsKey(_ key: String) {
        guard let device = bootedDevice, let app = selectedApp else { return }
        confirmation = Confirmation(
            title: String(localized: "Delete “\(key)”?"),
            message: String(localized: "\(app.name) on \(device.name) is closed and the key is deleted. This can't be undone."),
            button: String(localized: "Delete Key"),
            isInEditor: true
        ) { [self] in
            await perform(String(localized: "Deleted “\(key)”.")) {
                await service.terminate(app.bundleIdentifier, on: device.udid)
                let plist = try await preferences(udid: device.udid, app: app.bundleIdentifier)
                // As it is now: it may have shut down while the question was up.
                let current = try await service.devices().first { $0.udid == device.udid } ?? device
                try await defaultsStore.delete(key, at: plist, device: current)
                try await reloadDefaults(udid: device.udid, app: app.bundleIdentifier)
            }
        }
    }

    private func preferences(udid: String, app: String) async throws -> URL {
        let container = try await service.dataContainer(of: app, on: udid)
        return try UserDefaultsStore.containedPlistURL(container: container, bundleIdentifier: app)
    }

    private func reloadDefaults(udid: String, app: String) async throws {
        guard let device = devices.first(where: { $0.udid == udid }) else { return }
        let entries = try await defaultsStore.entries(
            at: preferences(udid: udid, app: app), device: device)
        guard udid == selectedUDID, app == selectedBundleIdentifier else { return }
        defaultsEntries = entries
    }

    func requestKeychainReset() {
        guard let device = bootedDevice, isUnambiguous(device) else { return }
        confirmation = Confirmation(
            title: String(localized: "Reset the keychain?"),
            message: String(localized: "This clears the keychain of every app on \(device.name)."),
            button: String(localized: "Reset")
        ) { [self] in
            await perform(String(localized: "Keychain reset.")) {
                try await service.resetKeychain(on: device.udid)
            }
        }
    }

    func requestUninstall() {
        guard let device = bootedDevice, let app = selectedApp, isUnambiguous(device) else { return }
        confirmation = Confirmation(
            title: String(localized: "Uninstall \(app.name)?"),
            message: String(localized: "The app and its data are removed from \(device.name)."),
            button: String(localized: "Uninstall")
        ) { [self] in
            await perform(String(localized: "\(app.name) uninstalled.")) {
                try await service.uninstall(app.bundleIdentifier, on: device.udid)
                try await reload()
            }
        }
    }

    // MARK: Quick tests

    func open(link: String) async {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme != nil else {
            notice = Notice(text: String(localized: "Write a full URL, such as myapp://profile."), isError: true)
            return
        }
        await onDevice { udid in try await service.open(url, on: udid) }
    }

    func sendPush(_ payload: String) async {
        await onApp(String(localized: "Notification sent.")) { udid, app in
            try await service.push(PushPayload.validate(payload), to: app, on: udid)
        }
    }

    func save(_ link: DeepLink) {
        updatePresets { $0.add(link) }
    }

    func remove(_ link: DeepLink) {
        updatePresets { $0.deepLinks.removeAll { $0 == link } }
    }

    func save(_ preset: PushPreset) {
        updatePresets { $0.add(preset) }
    }

    func remove(_ preset: PushPreset) {
        updatePresets { $0.pushPresets.removeAll { $0 == preset } }
    }

    private func updatePresets(_ change: (inout AppPresets) -> Void) {
        guard let app = selectedBundleIdentifier else { return }
        do {
            try presetStore.update(app, change)
        } catch {
            notice = Notice(text: error.localizedDescription, isError: true)
        }
    }

    func importProject(from url: URL) {
        do {
            let count = try presetStore.importProject(ProjectFile.read(url))
            notice = Notice(text: String(localized: "Presets imported for \(count) apps."))
        } catch {
            notice = Notice(
                text: String(localized: "Could not import \(url.lastPathComponent): \(error.localizedDescription)"),
                isError: true)
        }
    }

    // MARK: Screenshots

    func copyScreenshot() async {
        await onDevice(String(localized: "Screenshot copied.")) { udid in
            platform.copyImage(try await screenshot(of: udid))
        }
    }

    func saveScreenshot() async {
        await onDevice { udid in
            if try await platform.saveImage(try await screenshot(of: udid)) {
                notice = Notice(text: String(localized: "Screenshot saved."))
            }
        }
    }

    private func screenshot(of udid: String) async throws -> Data {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("SimPilot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try await service.screenshot(of: udid, to: file)
        return try Data(contentsOf: file)
    }

    // MARK: Cleanup

    func requestDeleteUnavailable() {
        let unavailable = DiskCleanup.unavailable(in: devices)
        guard !unavailable.isEmpty else { return }
        let size = DiskCleanup.format(DiskCleanup.totalSize(of: unavailable))
        confirmation = Confirmation(
            title: String(localized: "Delete unavailable simulators?"),
            message: String(localized: "Removes \(unavailable.count) simulators this Xcode can't run (\(size)). This can't be undone."),
            details: unavailable.map { "\($0.name) · \($0.runtimeName)" },
            button: String(localized: "Delete")
        ) { [self] in
            await perform(String(localized: "Unavailable simulators deleted.")) {
                // Only the ones listed: others may have become unavailable since.
                try await service.deleteUnavailable(unavailable.map(\.udid))
                try await reload()
            }
        }
    }

    func requestDelete(_ device: SimDevice) {
        guard DiskCleanup.canDelete(device) else { return }
        confirmation = Confirmation(
            title: String(localized: "Delete \(device.name)?"),
            message: String(localized: "\(device.runtimeName), \(DiskCleanup.format(device.diskSize)). Its apps and data are lost for good."),
            button: String(localized: "Delete")
        ) { [self] in
            await perform(String(localized: "\(device.name) deleted.")) {
                try await service.delete(device.udid)
                try await reload()
            }
        }
    }

    /// While something else runs, the question stays up instead of being accepted and dropped.
    func confirm() async {
        guard !isBusy, let pending = confirmation else { return }
        confirmation = nil
        await pending.action()
    }
}
