import SwiftUI

enum PanelTab: String, CaseIterable, Identifiable {
    case qa, app, test, disk

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .qa: "QA"
        case .app: "App"
        case .test: "Test"
        case .disk: "Disk"
        }
    }
}

struct PanelView: View {
    @Bindable var model: AppModel
    @State private var tab = PanelTab.qa

    var body: some View {
        VStack(spacing: 0) {
            SelectionHeader(model: model)
                .padding(12)
            Picker("Section", selection: $tab) {
                ForEach(PanelTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch tab {
                    case .qa: QAView(model: model)
                    case .app: SandboxView(model: model)
                    case .test: QuickTestsView(model: model)
                    case .disk: DiskView(model: model)
                    }
                }
                .padding(12)
            }
            Divider()
            footer
        }
        .frame(width: 380, height: 540)
        .overlay {
            if let confirmation = model.confirmation {
                ConfirmationView(model: model, confirmation: confirmation)
            }
        }
        .task { await model.refresh() }
        // The panel's window is reused, so reopening it has to refresh too.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await model.refresh() }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if model.isBusy {
                ProgressView().controlSize(.small)
            }
            if let notice = model.notice {
                Label(notice.text, systemImage: notice.isError ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(notice.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(3)
                    .help(notice.text)
                    .textSelection(.enabled)
            }
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct SelectionHeader: View {
    let model: AppModel

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Text("Simulator")
                devicePicker
                HStack(spacing: 4) {
                    if let device = model.selectedDevice {
                        if device.isBooted {
                            Button("Shut Down", systemImage: "power") { Task { await model.shutdown() } }
                        } else {
                            Button("Boot", systemImage: "play.fill") { Task { await model.boot() } }
                        }
                    }
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                        .keyboardShortcut("r")
                }
                .labelStyle(.iconOnly)
            }
            GridRow {
                Text("App")
                Picker("App", selection: Binding(
                    get: { model.selectedBundleIdentifier },
                    set: { model.selectApp($0) })
                ) {
                    if model.apps.isEmpty {
                        Text(model.bootedDevice == nil ? "Boot the simulator to see its apps" : "No user apps installed")
                            .tag(String?.none)
                    }
                    ForEach(model.apps) { app in
                        Text(verbatim: "\(app.name) — \(app.bundleIdentifier)").tag(String?.some(app.bundleIdentifier))
                    }
                }
                .labelsHidden()
                .gridCellColumns(2)
            }
        }
        .disabled(model.isBusy)
    }

    private var devicePicker: some View {
        Picker("Simulator", selection: Binding(
            get: { model.selectedUDID ?? "" },
            set: { udid in Task { await model.selectDevice(udid) } })
        ) {
            if model.iosDevices.isEmpty {
                Text("No iOS simulators").tag("")
            }
            let booted = model.iosDevices.filter(\.isBooted)
            let available = model.iosDevices.filter { !$0.isBooted }
            if !booted.isEmpty {
                Section("Booted") { rows(booted) }
            }
            if !available.isEmpty {
                Section("Available") { rows(available) }
            }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity)
    }

    private func rows(_ devices: [SimDevice]) -> some View {
        ForEach(devices) { device in
            Text(verbatim: "\(device.name) · \(device.runtimeName)").tag(device.udid)
        }
    }
}

/// Drawn inside the panel: a system alert would take focus and close the menu bar window.
private struct ConfirmationView: View {
    let model: AppModel
    let confirmation: Confirmation

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.35))
            VStack(spacing: 10) {
                Text(confirmation.title).font(.headline)
                Text(confirmation.message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                HStack {
                    Button("Cancel") { model.confirmation = nil }
                        .keyboardShortcut(.cancelAction)
                    Button(confirmation.button, role: .destructive) { Task { await model.confirm() } }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                }
            }
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(32)
        }
    }
}

struct SectionBox<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
        } label: {
            Text(title).font(.headline)
        }
    }
}
