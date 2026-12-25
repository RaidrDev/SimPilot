import SwiftUI

@main
struct SimPilotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: delegate.model, windows: delegate.windows)
        } label: {
            if delegate.model.notice?.isError == true {
                Image(systemName: "exclamationmark.triangle")
            } else {
                Image(nsImage: MenuBarIcon.image)
            }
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
