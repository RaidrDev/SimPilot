import SwiftUI

struct MenuContent: View {
    let model: AppModel
    @Bindable var windows: WindowController

    var body: some View {
        // The side window may be hidden, so failures show here too.
        if let notice = model.notice, notice.isError {
            Text(verbatim: "⚠️ \(notice.text.prefix(120))")
            Divider()
        }
        if let device = model.selectedDevice {
            Text(verbatim: "\(device.name) · \(device.runtimeName)")
        }
        Button("Copy Screenshot") { Task { await model.copyScreenshot() } }
            .disabled(model.bootedDevice == nil)
        Button("Save Screenshot…") { Task { await model.saveScreenshot() } }
            .disabled(model.bootedDevice == nil)
        Divider()
        Menu(model.selectedApp?.name ?? String(localized: "No app")) {
            Button("Launch") { Task { await model.launch() } }
            Button("Open Data Folder") { Task { await model.openDataContainer() } }
            Button("User Defaults Editor") { windows.showDefaults() }
            Divider()
            ForEach(model.presets.deepLinks, id: \.name) { link in
                Button(link.name) { Task { await model.open(link: link.url) } }
            }
            ForEach(model.presets.pushPresets, id: \.name) { preset in
                Button("Send \(preset.name)") { Task { await model.sendPush(preset.payload) } }
            }
        }
        .disabled(model.selectedApp == nil)
        Menu("Appearance") {
            Button("Light") { Task { await model.setAppearance(.light) } }
            Button("Dark") { Task { await model.setAppearance(.dark) } }
        }
        .disabled(model.bootedDevice == nil)
        Divider()
        Toggle("Show Side Window with Simulator", isOn: $windows.followsSimulator)
        Button("Open Side Window") { windows.openSideWindow() }
        Divider()
        Button("Quit SimPilot") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}
