import AppKit
import SwiftUI

enum SideStyle {
    static let width: CGFloat = 280
    static let radius: CGFloat = 16
}

/// One translucent block of the side window.
struct Card<Content: View>: View {
    var padding: CGFloat = 12
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(padding)
            .frame(width: SideStyle.width, alignment: .leading)
            .background(Backdrop())
            .clipShape(RoundedRectangle(cornerRadius: SideStyle.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SideStyle.radius, style: .continuous)
                    .strokeBorder(.white.opacity(0.12)))
    }
}

private struct Backdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct Header: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }
}

/// A flat button that fills its share of a row.
struct TileButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 26)
            .background(
                selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.white.opacity(0.1)),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
            .contentShape(Rectangle())
    }
}

/// A row of icon tabs with the current one underlined.
struct IconTabs<Tab: Hashable>: View {
    let tabs: [(tab: Tab, symbol: String, title: LocalizedStringKey)]
    @Binding var selection: Tab

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.tab) { item in
                Button {
                    selection = item.tab
                } label: {
                    Image(systemName: item.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(selection == item.tab ? Color.accentColor : .primary)
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .overlay(alignment: .bottom) {
                            if selection == item.tab {
                                Capsule().fill(Color.accentColor).frame(width: 22, height: 2).offset(y: 5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.title)
                .accessibilityLabel(Text(item.title))
                .accessibilityAddTraits(selection == item.tab ? .isSelected : [])
            }
        }
    }
}
