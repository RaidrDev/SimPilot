import Foundation

/// One thing on the simulator's screen, as iOS describes it to accessibility.
struct UIElement: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case button, text, heading, field, toggle = "switch", slider, image, other
    }

    var kind: Kind
    var label: String
    var value: String = ""
    var identifier: String = ""

    /// `button "Continue" #continue =1`
    var description: String {
        var parts = [kind.rawValue]
        if !label.isEmpty { parts.append("\"\(Self.oneLine(label))\"") }
        if !identifier.isEmpty, identifier != label { parts.append("#\(identifier)") }
        if !value.isEmpty { parts.append("=\"\(Self.oneLine(value))\"") }
        return parts.joined(separator: " ")
    }

    private static func oneLine(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: "⏎")
        return flat.count > 120 ? String(flat.prefix(120)) + "…" : flat
    }
}

enum ScrollDirection: String, Sendable {
    case up, down, left, right
}

/// A screen read once, whose elements can still be acted on.
protocol UIScreen: Sendable {
    var elements: [UIElement] { get }
    func press(_ index: Int) throws
    func setText(_ text: String, at index: Int) throws
    /// Scrolls the page that holds the element, or the screen's main scroll view.
    func scroll(_ direction: ScrollDirection, at index: Int?) throws
}

/// Reads simulators' screens. Behind a protocol so tests need no Simulator.
protocol SimulatorUI: Sendable {
    func screen(of device: SimDevice) async throws -> UIScreen
}

struct UIError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}
