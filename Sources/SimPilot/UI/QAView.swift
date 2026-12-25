import SwiftUI

struct QAView: View {
    let model: AppModel
    @State private var customLanguage = ""

    var body: some View {
        Group {
            SectionBox(title: "Appearance") {
                HStack {
                    choice("Light", "sun.max", selected: model.appearance == .light) {
                        await model.setAppearance(.light)
                    }
                    choice("Dark", "moon", selected: model.appearance == .dark) {
                        await model.setAppearance(.dark)
                    }
                }
            }
            SectionBox(title: "Dynamic Type") {
                HStack {
                    choice("Standard", "textformat.size.smaller", selected: model.contentSize == .standard) {
                        await model.setContentSize(.standard)
                    }
                    choice("Large", "textformat.size", selected: model.contentSize == .larger) {
                        await model.setContentSize(.larger)
                    }
                    choice("AX Max", "textformat.size.larger", selected: model.contentSize == .accessibilityMax) {
                        await model.setContentSize(.accessibilityMax)
                    }
                }
            }
            SectionBox(title: "Language") {
                HStack {
                    Button { relaunch(.english) } label: { Text(verbatim: "en-US") }
                    Button { relaunch(.spanish) } label: { Text(verbatim: "es-ES") }
                    TextField("fr-FR", text: $customLanguage)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(relaunchCustom)
                    Button("Relaunch", action: relaunchCustom)
                        .disabled(AppLanguage(custom: customLanguage) == nil)
                }
                .disabled(model.selectedApp == nil)
                Text("Relaunches the selected app in that language. The simulator's settings don't change.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            SectionBox(title: "Status Bar") {
                HStack {
                    Button("Clean for Screenshots", systemImage: "sparkles") {
                        Task { await model.cleanStatusBar() }
                    }
                    Button("Restore") { Task { await model.restoreStatusBar() } }
                }
            }
            SectionBox(title: "Screenshot") {
                HStack {
                    Button("Copy to Clipboard", systemImage: "doc.on.clipboard") {
                        Task { await model.copyScreenshot() }
                    }
                    Button("Save PNG…", systemImage: "square.and.arrow.down") {
                        Task { await model.saveScreenshot() }
                    }
                }
            }
        }
        .disabled(model.isBusy || model.bootedDevice == nil)
    }

    private func choice(
        _ title: LocalizedStringKey, _ symbol: String, selected: Bool, action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
        } label: {
            // A trailing checkmark marks the current value: a tint alone barely shows on macOS.
            HStack(spacing: 4) {
                Label(title, systemImage: symbol)
                if selected { Image(systemName: "checkmark").font(.caption.bold()) }
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func relaunch(_ language: AppLanguage) {
        Task { await model.relaunch(language: language) }
    }

    private func relaunchCustom() {
        if let language = AppLanguage(custom: customLanguage) { relaunch(language) }
    }
}
