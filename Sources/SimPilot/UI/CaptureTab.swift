import SwiftUI

struct CaptureTab: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 8) {
            Card {
                Header("Screenshot")
                HStack {
                    Button("Copy", systemImage: "doc.on.clipboard") { Task { await model.copyScreenshot() } }
                    Button("PNG…", systemImage: "square.and.arrow.down") { Task { await model.saveScreenshot() } }
                }
                .buttonStyle(TileButtonStyle())
            }
            Card {
                Header("Status Bar")
                HStack {
                    Button("9:41", systemImage: "clock") { Task { await model.cleanStatusBar() } }
                        .help("Clean for Screenshots")
                    Button("Restore", systemImage: "arrow.uturn.backward") { Task { await model.restoreStatusBar() } }
                }
                .buttonStyle(TileButtonStyle())
            }
        }
        .disabled(model.bootedDevice == nil)
    }
}
