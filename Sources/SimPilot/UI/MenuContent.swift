import SwiftUI

struct MenuContent: View {
    let model: AppModel
    @Bindable var windows: WindowController

    var body: some View {
        Section("Simulators") {
            let shown = model.iosDevices.filter { $0.isBooted || model.claim(on: $0.udid) != nil }
            if shown.isEmpty { Text("Nothing running") }
            ForEach(shown) { device in
                Menu {
                    simulatorActions(device)
                } label: {
                    if let claim = model.claim(on: device.udid) {
                        Text(verbatim: "\(device.name) — \(claim.ownerLabel)")
                    } else {
                        Text("\(device.name) — yours")
                    }
                }
            }
            if !model.staleClaims.isEmpty {
                Button("Clean Up Abandoned (\(model.staleClaims.count))…") { model.requestCleanUp() }
            }
        }
        Divider()
        Menu(model.selectedApp?.name ?? String(localized: "No app")) {
            Button("Launch") { Task { await model.launch() } }
            Button("Open Data Folder") { Task { await model.openDataContainer() } }
            Button("User Defaults Editor") { windows.showDefaults() }
            Menu("Reset Permissions") {
                Button("All") { Task { await model.privacy(.reset, .all) } }
            }
            Divider()
            ForEach(model.presets.deepLinks, id: \.name) { link in
                Button(link.name) { Task { await model.open(link: link.url) } }
            }
            ForEach(model.presets.pushPresets, id: \.name) { preset in
                Button("Send \(preset.name)") { Task { await model.sendPush(preset.payload) } }
            }
        }
        .disabled(model.selectedApp == nil)
        Divider()
        Button("Copy Instructions for Agents") { windows.copyAgentInstructions() }
        Button("Install “simpilot” Command") { windows.installCommandLineTool() }
        Divider()
        Toggle("Show Side Window with Simulator", isOn: $windows.followsSimulator)
        Button("Open Side Window") { windows.openSideWindow() }
        Divider()
        Button("Quit SimPilot") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }

    @ViewBuilder
    private func simulatorActions(_ device: SimDevice) -> some View {
        Button("Open Side Window") {
            Task {
                await model.selectDevice(device.udid)
                windows.openSideWindow()
            }
        }
        if device.isBooted {
            Button("Copy Screenshot") {
                Task {
                    await model.selectDevice(device.udid)
                    await model.copyScreenshot()
                }
            }
            Button("Shut Down") {
                Task {
                    await model.selectDevice(device.udid)
                    await model.shutdown()
                }
            }
        }
        if let claim = model.claim(on: device.udid) {
            Divider()
            if claim.temporary {
                Button("Delete Temporary Simulator…") { Task { await model.requestRelease(claim) } }
            } else {
                Button("Release Claim") { Task { await model.requestRelease(claim) } }
            }
        }
    }
}
