import SwiftUI

struct SandboxView: View {
    let model: AppModel
    @State private var filter = ""

    private var entries: [DefaultsEntry] {
        model.defaultsEntries.filter { filter.isEmpty || $0.key.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        Group {
            SectionBox(title: "Sandbox") {
                HStack {
                    Button("Open Data Folder", systemImage: "folder") {
                        Task { await model.openDataContainer() }
                    }
                    Button("Uninstall…", systemImage: "trash", role: .destructive) { model.requestUninstall() }
                }
                .disabled(model.selectedApp == nil)
                Button("Reset Keychain…", systemImage: "key", role: .destructive) { model.requestKeychainReset() }
            }
            SectionBox(title: "UserDefaults") {
                HStack {
                    TextField("Filter keys", text: $filter).textFieldStyle(.roundedBorder)
                    Button("Reload", systemImage: "arrow.clockwise") { Task { await model.loadDefaults() } }
                        .labelStyle(.iconOnly)
                }
                Text("Deleting a key closes the app first, so it can't write it back.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if entries.isEmpty {
                    Text("No keys").foregroundStyle(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(entries) { entry in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: entry.key).font(.callout.monospaced())
                                Text(verbatim: entry.preview)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .textSelection(.enabled)
                            Spacer()
                            Button("Delete Key", systemImage: "trash") {
                                Task { await model.deleteDefaultsKey(entry.key) }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .task(id: "\(model.selectedUDID ?? "")/\(model.selectedBundleIdentifier ?? "")") {
                await model.showDefaults()
            }
            .onDisappear { model.hideDefaults() }
        }
        .disabled(model.isBusy || model.bootedDevice == nil)
    }
}
