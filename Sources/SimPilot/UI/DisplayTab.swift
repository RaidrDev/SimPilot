import SwiftUI

struct DisplayTab: View {
    let model: AppModel

    var body: some View {
        Card {
            Header("Appearance")
            HStack {
                option("Light", model.appearance == .light) { await model.setAppearance(.light) }
                option("Dark", model.appearance == .dark) { await model.setAppearance(.dark) }
            }
            Header("Dynamic Type")
            HStack {
                option("Standard", model.contentSize == .standard) { await model.setContentSize(.standard) }
                option("Large", model.contentSize == .larger) { await model.setContentSize(.larger) }
                option("AX Max", model.contentSize == .accessibilityMax) {
                    await model.setContentSize(.accessibilityMax)
                }
            }
        }
        .disabled(model.bootedDevice == nil)
    }

    private func option(
        _ title: LocalizedStringKey, _ selected: Bool, action: @escaping () async -> Void
    ) -> some View {
        Button(title) { Task { await action() } }
            .buttonStyle(TileButtonStyle(selected: selected))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
