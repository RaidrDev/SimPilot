import SwiftUI

struct DefaultsView: View {
    let model: AppModel
    @State private var filter = ""

    private var entries: [DefaultsEntry] {
        model.defaultsEntries.filter {
            filter.isEmpty || $0.key.localizedCaseInsensitiveContains(filter)
                || $0.preview.localizedCaseInsensitiveContains(filter)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: model.defaultsTitle).font(.headline).lineLimit(2)
                Spacer()
                Text("Deleting a key closes the app first, so it can't write it back.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            List(entries) { entry in
                HStack(spacing: 12) {
                    Text(verbatim: entry.key).lineLimit(1).help(entry.key)
                    Spacer()
                    Text(verbatim: entry.preview)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(entry.preview)
                    Button("Delete Key", systemImage: "trash") {
                        model.requestDeleteDefaultsKey(entry.key)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
                .textSelection(.enabled)
            }
            .overlay {
                if entries.isEmpty { Text("No keys").foregroundStyle(.secondary) }
            }
            Divider()
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $filter).textFieldStyle(.plain)
                if let notice = model.notice, notice.isError {
                    Text(verbatim: notice.text).foregroundStyle(.red).lineLimit(2)
                }
                Button("Reload", systemImage: "arrow.clockwise") { Task { await model.loadDefaults() } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            .padding(10)
        }
        .frame(minWidth: 440, minHeight: 300)
        .disabled(model.isBusy || model.bootedDevice == nil || model.confirmation?.isInEditor == true)
        .overlay {
            if let confirmation = model.confirmation, confirmation.isInEditor {
                ConfirmationView(model: model, confirmation: confirmation)
                    .environment(\.colorScheme, .dark)
            }
        }
    }
}
