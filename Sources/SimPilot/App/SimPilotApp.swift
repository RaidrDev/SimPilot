import SwiftUI

@main
struct SimPilotApp: App {
    @State private var model = AppModel(
        simctl: ProcessSimctlExecutor(),
        presetStore: PresetStore(file: PresetStore.defaultFile),
        platform: .mac)

    var body: some Scene {
        MenuBarExtra("SimPilot", systemImage: "iphone.gen3.radiowaves.left.and.right") {
            PanelView(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}
