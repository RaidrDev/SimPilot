import SwiftUI

enum AppSection: String, CaseIterable {
    case actions, links, push
}

struct AppTab: View {
    let model: AppModel
    let windows: WindowController?
    @State var section = AppSection.actions

    var body: some View {
        VStack(spacing: 8) {
            AppHeader(model: model)
            if model.selectedApp != nil {
                Card(padding: 8) {
                    IconTabs(tabs: [
                        (.actions, "bolt.fill", "Quick Actions"),
                        (.links, "link", "Deep Links"),
                        (.push, "bell", "Push Notification"),
                    ], selection: $section)
                }
                switch section {
                case .actions: QuickActionsView(model: model, windows: windows)
                case .links: DeepLinksView(model: model)
                case .push: PushView(model: model)
                }
            }
        }
    }
}

private struct AppHeader: View {
    let model: AppModel

    var body: some View {
        Card(padding: 10) {
            HStack(spacing: 10) {
                AppIcon(app: model.selectedApp)
                VStack(alignment: .leading, spacing: 1) {
                    if let app = model.selectedApp {
                        Text(verbatim: app.name).font(.headline).lineLimit(1)
                        if let version = app.version {
                            Text("Version \(version)").font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(model.bootedDevice == nil ? "Boot the simulator to see its apps" : "No user apps installed")
                            .font(.callout)
                    }
                }
                Spacer(minLength: 0)
                if !model.apps.isEmpty {
                    Menu {
                        ForEach(model.apps) { app in
                            Button {
                                model.selectApp(app.bundleIdentifier)
                            } label: {
                                Text(verbatim: "\(app.name) — \(app.bundleIdentifier)")
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 20)
                    .accessibilityLabel(Text("Choose App"))
                }
            }
        }
        .help(model.selectedApp?.bundleIdentifier ?? "")
    }
}

private struct AppIcon: View {
    let app: SimApp?

    var body: some View {
        Group {
            if let image = app?.bundlePath.flatMap(Self.load) {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary)
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }

    /// The loose icon PNG every iOS app ships next to its asset catalog.
    private static func load(_ bundlePath: String) -> NSImage? {
        let bundle = URL(fileURLWithPath: bundlePath)
        let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist"))
        let icons = info?["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        guard let name = (primary?["CFBundleIconFiles"] as? [String])?.last else { return nil }
        return ["@3x.png", "@2x.png", ".png"].lazy
            .compactMap { NSImage(contentsOf: bundle.appendingPathComponent(name + $0)) }
            .first
    }
}

private struct QuickActionsView: View {
    let model: AppModel
    let windows: WindowController?
    @State private var language = "es-ES"
    @State private var customLanguage = ""

    var body: some View {
        Card {
            // Stacked: the Spanish titles don't fit side by side.
            VStack {
                Button("User Defaults") { windows?.showDefaults() }
                Button("Reset Keychain…") { model.requestKeychainReset() }
            }
            .buttonStyle(TileButtonStyle())
            Header("Language")
            HStack {
                Picker("Language", selection: $language) {
                    Text(verbatim: "English (en-US)").tag("en-US")
                    Text(verbatim: "Español (es-ES)").tag("es-ES")
                    Text("Custom…").tag("")
                }
                .labelsHidden()
                Button("Relaunch", action: relaunch)
                    .buttonStyle(TileButtonStyle())
                    .frame(width: 90)
                    .disabled(chosen == nil)
            }
            if language.isEmpty {
                TextField("fr-FR", text: $customLanguage)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(relaunch)
            }
            Header("Lifecycle")
            HStack {
                Button("Launch") { Task { await model.launch() } }
                Button("Terminate") { Task { await model.terminate() } }
            }
            .buttonStyle(TileButtonStyle())
            Button("Uninstall…") { model.requestUninstall() }
                .buttonStyle(TileButtonStyle())
            Header("Directories")
            Button("Open Data Folder", systemImage: "folder") { Task { await model.openDataContainer() } }
                .buttonStyle(TileButtonStyle())
        }
    }

    private var chosen: AppLanguage? {
        AppLanguage(custom: language.isEmpty ? customLanguage : language)
    }

    private func relaunch() {
        if let chosen { Task { await model.relaunch(language: chosen) } }
    }
}

/// A saved deep link or push preset: one click runs it.
private struct PresetTile: View {
    let name: String
    let symbol: String
    let run: () -> Void
    var edit: (() -> Void)?
    let remove: () -> Void

    var body: some View {
        Button(action: run) {
            HStack {
                Text(verbatim: name).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: symbol)
            }
        }
        .buttonStyle(TileButtonStyle())
        .contextMenu {
            if let edit { Button("Edit", action: edit) }
            Button("Remove", action: remove)
        }
    }
}

private let presetColumns = [GridItem(.flexible()), GridItem(.flexible())]

private struct DeepLinksView: View {
    let model: AppModel
    @State private var url = ""
    @State private var name = ""
    @State private var isAdding = false

    var body: some View {
        Card {
            if !model.presets.deepLinks.isEmpty {
                LazyVGrid(columns: presetColumns, spacing: 8) {
                    ForEach(model.presets.deepLinks, id: \.name) { link in
                        PresetTile(name: link.name, symbol: "link") {
                            Task { await model.open(link: link.url) }
                        } remove: {
                            model.remove(link)
                        }
                        .help(link.url)
                    }
                }
            }
            HStack {
                TextField("myapp://path or https://…", text: $url)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(open)
                Button("Open", action: open)
                    .buttonStyle(TileButtonStyle())
                    .frame(width: 70)
                    .disabled(url.isEmpty)
            }
            if isAdding {
                HStack {
                    TextField("Favorite name", text: $name).textFieldStyle(.roundedBorder)
                    Button("Save") {
                        model.save(DeepLink(name: name.isEmpty ? url : name, url: url))
                        name = ""
                        isAdding = false
                    }
                    .buttonStyle(TileButtonStyle())
                    .frame(width: 70)
                    .disabled(url.isEmpty)
                }
            }
            Divider()
            HStack {
                Button("Add Deeplink", systemImage: "plus") { isAdding.toggle() }
                Spacer()
                ImportButton(model: model)
            }
            .buttonStyle(.borderless)
        }
    }

    private func open() {
        Task { await model.open(link: url) }
    }
}

private struct PushView: View {
    let model: AppModel
    @State private var payload = PushPayload.template
    @State private var name = ""
    @State private var isEditing = false

    var body: some View {
        Card {
            if !model.presets.pushPresets.isEmpty {
                LazyVGrid(columns: presetColumns, spacing: 8) {
                    ForEach(model.presets.pushPresets, id: \.name) { preset in
                        PresetTile(name: preset.name, symbol: "paperplane") {
                            Task { await model.sendPush(preset.payload) }
                        } edit: {
                            payload = preset.payload
                            name = preset.name
                            isEditing = true
                        } remove: {
                            model.remove(preset)
                        }
                    }
                }
            }
            if isEditing {
                CodeEditor(text: $payload)
                    .frame(height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                HStack {
                    TextField("Preset name", text: $name).textFieldStyle(.roundedBorder)
                    Button("Save") { model.save(PushPreset(name: name, payload: payload)) }
                        .buttonStyle(TileButtonStyle())
                        .frame(width: 70)
                        .disabled(name.isEmpty)
                }
                Button("Send", systemImage: "paperplane") { Task { await model.sendPush(payload) } }
                    .buttonStyle(TileButtonStyle(selected: true))
            }
            Divider()
            HStack {
                Button("Add Push", systemImage: "plus") { isEditing.toggle() }
                Spacer()
                ImportButton(model: model)
            }
            .buttonStyle(.borderless)
        }
    }
}

private struct ImportButton: View {
    let model: AppModel

    var body: some View {
        Button("Import .simpilot.json…", systemImage: "square.and.arrow.down.on.square") {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            panel.showsHiddenFiles = true
            NSApp.activate()
            panel.begin { response in
                if response == .OK, let file = panel.url { model.importProject(from: file) }
            }
        }
        .labelStyle(.iconOnly)
        .help("Import .simpilot.json…")
    }
}
