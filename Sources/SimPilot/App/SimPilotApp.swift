import SwiftUI

@main
struct SimPilotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("SimPilot", systemImage: "iphone.gen3.radiowaves.left.and.right") {
            MenuContent(model: delegate.model, windows: delegate.windows)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel(
        simctl: ProcessSimctlExecutor(),
        presetStore: PresetStore(file: PresetStore.defaultFile),
        platform: .mac)
    lazy var windows = WindowController(model: model)

    func applicationDidFinishLaunching(_ notification: Notification) {
        windows.start()
    }
}
