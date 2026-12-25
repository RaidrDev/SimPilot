import SwiftUI

enum SideTab: String, CaseIterable {
    case capture, app, display, disk
}

struct SidePanelView: View {
    let model: AppModel
    let windows: WindowController?
    @State var tab = SideTab.app

    var body: some View {
        VStack(spacing: 8) {
            toolbar
            DeviceCard(model: model)
            if let windows, !windows.canReadWindowTitles, model.iosDevices.filter(\.isBooted).count > 1 {
                Card {
                    Text("To follow the simulator you're using, allow SimPilot in Accessibility.")
                        .font(.callout)
                    Button("Allow…") { windows.requestWindowTitleAccess() }
                        .buttonStyle(TileButtonStyle())
                }
            }
            Group {
                switch tab {
                case .capture: CaptureTab(model: model)
                case .app: AppTab(model: model, windows: windows)
                case .display: DisplayTab(model: model)
                case .disk: DiskView(model: model)
                }
            }
            .disabled(model.isBusy)
            if model.isBusy || model.notice != nil { status }
        }
        .frame(width: SideStyle.width)
        .overlay {
            if let confirmation = model.confirmation, !confirmation.isInEditor {
                ConfirmationView(model: model, confirmation: confirmation)
            }
        }
    }

    private var toolbar: some View {
        Card(padding: 8) {
            HStack(spacing: 4) {
                IconTabs(tabs: [
                    (.capture, "camera.viewfinder", "Captures"),
                    (.app, "command", "App Actions"),
                    (.display, "switch.2", "Display"),
                    (.disk, "internaldrive", "Disk"),
                ], selection: $tab)
                Menu {
                    Button("Refresh") { Task { await model.refresh() } }
                    Button("Close Side Window") { windows?.closeSideWindow() }
                    Divider()
                    Button("Quit SimPilot") { NSApplication.shared.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 28)
                .accessibilityLabel(Text("More"))
            }
        }
    }

    private var status: some View {
        Card(padding: 8) {
            HStack(spacing: 8) {
                if model.isBusy { ProgressView().controlSize(.small) }
                if let notice = model.notice {
                    Label(notice.text, systemImage: notice.isError ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(notice.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .font(.callout)
                        .lineLimit(4)
                        .help(notice.text)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

private struct DeviceCard: View {
    let model: AppModel

    var body: some View {
        Card(padding: 8) {
            HStack(spacing: 8) {
                Menu {
                    let booted = model.iosDevices.filter(\.isBooted)
                    let available = model.iosDevices.filter { !$0.isBooted }
                    if !booted.isEmpty { Section("Booted") { rows(booted) } }
                    if !available.isEmpty { Section("Available") { rows(available) } }
                } label: {
                    if let device = model.selectedDevice {
                        Text(verbatim: "\(device.name) · \(device.runtimeName)")
                    } else {
                        Text("No iOS simulators")
                    }
                }
                .menuStyle(.borderlessButton)
                Spacer(minLength: 0)
                if let device = model.selectedDevice {
                    Button {
                        if device.isBooted {
                            model.requestShutdown()
                        } else {
                            Task { await model.boot() }
                        }
                    } label: {
                        Image(systemName: device.isBooted ? "power" : "play.fill")
                    }
                    .buttonStyle(.borderless)
                    .help(device.isBooted ? "Shut Down" : "Boot")
                    .accessibilityLabel(Text(device.isBooted ? "Shut Down" : "Boot"))
                }
            }
        }
        .disabled(model.isBusy)
    }

    private func rows(_ devices: [SimDevice]) -> some View {
        ForEach(devices) { device in
            Button {
                Task { await model.pickDevice(device.udid) }
            } label: {
                Text(verbatim: "\(device.name) · \(device.runtimeName)")
            }
        }
    }
}

/// Drawn inside the panel: a system alert would take focus from the Simulator.
struct ConfirmationView: View {
    let model: AppModel
    let confirmation: Confirmation

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: SideStyle.radius).fill(.black.opacity(0.55))
            Card {
                Text(confirmation.title).font(.headline)
                Text(confirmation.message).font(.callout)
                if !confirmation.details.isEmpty {
                    ScrollView {
                        Text(verbatim: confirmation.details.joined(separator: "\n"))
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 90)
                }
                HStack {
                    Button("Cancel") { model.confirmation = nil }
                        .buttonStyle(TileButtonStyle())
                        .keyboardShortcut(.cancelAction)
                    Button(confirmation.button, role: .destructive) { Task { await model.confirm() } }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(model.isBusy)
                }
            }
            .padding(8)
        }
    }
}
