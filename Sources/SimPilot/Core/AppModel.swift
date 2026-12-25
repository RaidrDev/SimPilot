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
    let button: String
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
    var notice: Notice?
    var confirmation: Confirmation?
    private(set) var presetStore: PresetStore

    private(set) var claims: [Claim] = []

    let service: SimulatorService
    private let claimService: ClaimService?
    private let defaultsStore: UserDefaultsStore
    private let platform: Platform

    init(simctl: SimctlExecuting, presetStore: PresetStore, platform: Platform, registry: ClaimRegistry? = nil) {
        service = SimulatorService(simctl: simctl)
        claimService = registry.map { ClaimService(service: SimulatorService(simctl: simctl), registry: $0) }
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
    var presets: AppPresets { selectedBundleIdentifier.map(presetStore.presets(for:)) ?? AppPresets() }

    func refresh() async {
        await perform(keepingNotice: true) { try await self.reload() }
    }

    func selectDevice(_ udid: String) async {
        guard udid != selectedUDID else { return }
        selectedUDID = udid
        clearDeviceState()
        await perform { try await self.loadSelectedDevice() }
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

    func selectApp(_ bundleIdentifier: String?) {
        selectedBundleIdentifier = bundleIdentifier
        defaultsEntries = []
        defaultsRequest = nil
    }

    private func reload() async throws {
        devices = try await service.devices()
        claims = try claimService?.registry.claims() ?? []
        let booted = iosDevices.filter(\.isBooted)
        let justBooted = booted.filter { !bootedUDIDs.contains($0.udid) }
        let wentAway = selectedUDID.map { bootedUDIDs.contains($0) && bootedDevice == nil } ?? false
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
        selectApp(nil)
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
            selectApp(apps.first?.bundleIdentifier)
        }
    }

    // MARK: Claims

    func claim(on udid: String) -> Claim? { claims.first { $0.udid == udid } }

    var staleClaims: [Claim] { claims.filter { $0.isStale(now: Date()) } }

    /// Releasing a temporary simulator deletes it, so that one asks first.
    func requestRelease(_ claim: Claim) async {
        guard claim.temporary else { return await release(claim) }
        let name = devices.first { $0.udid == claim.udid }?.name ?? claim.udid
        confirmation = Confirmation(
            title: String(localized: "Delete \(name)?"),
            message: String(localized: "SimPilot created it for \(claim.ownerLabel). Its apps and data are lost for good."),
            button: String(localized: "Delete")
        ) { [self] in await release(claim) }
    }

    private func release(_ claim: Claim) async {
        await perform(String(localized: "Released.")) {
            try await claimService?.release { $0.udid == claim.udid }
            try await reload()
        }
    }

    func requestCleanUp() {
        let stale = staleClaims
        guard !stale.isEmpty else { return }
        let owners = stale.map(\.ownerLabel).joined(separator: ", ")
        confirmation = Confirmation(
            title: String(localized: "Clean up abandoned simulators?"),
            message: String(localized: "Releases what \(owners) left behind and deletes the temporary ones."),
            button: String(localized: "Clean Up")
        ) { [self] in
            await perform(String(localized: "Cleaned up.")) {
                try await claimService?.collectGarbage()
                try await reload()
            }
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

    func shutdown() async {
        await onDevice { udid in
            try await service.shutdown(udid)
            try await reload()
        }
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

    func privacy(_ action: PrivacyAction, _ kind: PrivacyService) async {
        await onApp(String(localized: "Permission updated.")) { udid, app in
            try await service.privacy(action, kind, of: app, on: udid)
        }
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
    func deleteDefaultsKey(_ key: String) async {
        guard let device = bootedDevice else { return }
        await onApp(String(localized: "Deleted “\(key)”.")) { udid, app in
            await service.terminate(app, on: udid)
            let plist = try await preferences(udid: udid, app: app)
            try await defaultsStore.delete(key, at: plist, device: device)
            try await reloadDefaults(udid: udid, app: app)
        }
    }

    private func preferences(udid: String, app: String) async throws -> URL {
        let container = try await service.dataContainer(of: app, on: udid)
        return UserDefaultsStore.plistURL(container: container, bundleIdentifier: app)
    }

    private func reloadDefaults(udid: String, app: String) async throws {
        guard let device = devices.first(where: { $0.udid == udid }) else { return }
        let entries = try await defaultsStore.entries(
            at: preferences(udid: udid, app: app), device: device)
        guard udid == selectedUDID, app == selectedBundleIdentifier else { return }
        defaultsEntries = entries
    }

    func requestKeychainReset() {
        guard let device = bootedDevice else { return }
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
        guard let device = bootedDevice, let app = selectedApp else { return }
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
            let count = try presetStore.importProject(Data(contentsOf: url))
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
            button: String(localized: "Delete")
        ) { [self] in
            await perform(String(localized: "Unavailable simulators deleted.")) {
                try await service.deleteUnavailable()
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

    func confirm() async {
        guard let pending = confirmation else { return }
        confirmation = nil
        await pending.action()
    }
}
