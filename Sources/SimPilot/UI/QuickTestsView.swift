import SwiftUI
import UniformTypeIdentifiers

struct QuickTestsView: View {
    let model: AppModel
    @State private var url = ""
    @State private var linkName = ""
    @State private var payload = PushPayload.template
    @State private var presetName = ""

    var body: some View {
        Group {
            SectionBox(title: "Deep Links") {
                HStack {
                    TextField("myapp://path or https://…", text: $url)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(openURL)
                    Button("Open", action: openURL).disabled(url.isEmpty)
                }
                HStack {
                    TextField("Favorite name", text: $linkName).textFieldStyle(.roundedBorder)
                    Button("Save Favorite", systemImage: "star") {
                        model.save(DeepLink(name: linkName.isEmpty ? url : linkName, url: url))
                        linkName = ""
                    }
                    .disabled(url.isEmpty || model.selectedApp == nil)
                }
                ForEach(model.presets.deepLinks, id: \.name) { link in
                    HStack {
                        Button {
                            url = link.url
                            Task { await model.open(link: link.url) }
                        } label: {
                            Label(link.name, systemImage: "link")
                        }
                        .buttonStyle(.link)
                        .help(link.url)
                        Spacer()
                        Button("Remove", systemImage: "xmark.circle") { model.remove(link) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                }
            }
            SectionBox(title: "Push Notification") {
                if !model.presets.pushPresets.isEmpty {
                    Menu("Presets") {
                        ForEach(model.presets.pushPresets, id: \.name) { preset in
                            Button(preset.name) {
                                payload = preset.payload
                                presetName = preset.name
                            }
                        }
                        Divider()
                        Menu("Remove Preset") {
                            ForEach(model.presets.pushPresets, id: \.name) { preset in
                                Button(preset.name) { model.remove(preset) }
                            }
                        }
                    }
                }
                CodeEditor(text: $payload)
                    .frame(height: 150)
                    .border(.separator)
                HStack {
                    TextField("Preset name", text: $presetName).textFieldStyle(.roundedBorder)
                    Button("Save Preset") { model.save(PushPreset(name: presetName, payload: payload)) }
                        .disabled(presetName.isEmpty || model.selectedApp == nil)
                    Button("Send", systemImage: "paperplane") { Task { await model.sendPush(payload) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.selectedApp == nil)
                }
            }
            Button("Import .simpilot.json…", systemImage: "square.and.arrow.down.on.square", action: importProject)
        }
        .disabled(model.isBusy || model.bootedDevice == nil)
    }

    private func openURL() {
        Task { await model.open(link: url) }
    }

    private func importProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.showsHiddenFiles = true
        NSApp.activate()
        panel.begin { response in
            if response == .OK, let file = panel.url { model.importProject(from: file) }
        }
    }
}
