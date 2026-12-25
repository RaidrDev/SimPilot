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
    var enabled = true

    /// Where the software keyboard is in a screen's elements. Its forty keys would bury
    /// everything else, and typing doesn't go through them.
    static func keyboardRange(in elements: [UIElement]) -> ClosedRange<Int>? {
        let keys = elements.indices.filter { elements[$0].kind == .button && elements[$0].label.count == 1 }
        guard keys.count >= 10, let first = keys.first, var last = keys.last else { return nil }
        let others: Set = ["shift", "delete", "more", "Emoji", "space", "Return", "dictation"]
        for index in elements.indices where index > last {
            let identifier = elements[index].identifier
            guard others.contains(identifier) || identifier.hasSuffix(":") || elements[index].label.count == 1
                    || identifier.isEmpty && elements[index].kind == .button else { break }
            last = index
        }
        // The suggestions above the keys come unnamed as controls.
        var start = first
        while start > 0, elements[start - 1].kind == .other { start -= 1 }
        return start...last
    }

    /// `button "Continue" #continue =1`
    var description: String {
        var parts = [kind.rawValue]
        if !label.isEmpty { parts.append("\"\(Self.oneLine(label))\"") }
        if !identifier.isEmpty, identifier != label { parts.append("#\(identifier)") }
        if !value.isEmpty { parts.append("=\"\(Self.oneLine(value))\"") }
        if !enabled { parts.append("(disabled)") }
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
    /// Presses the keyboard's return key, whatever it says.
    func submit() throws
    /// Scrolls the page that holds the element, or the screen's main scroll view.
    func scroll(_ direction: ScrollDirection, at index: Int?) throws
}

/// Reads simulators' screens. Behind a protocol so tests need no Simulator.
protocol SimulatorUI: Sendable {
    /// `deep` also asks point by point, which finds what the tree leaves out (web views, some
    /// bars) and takes a couple of seconds.
    func screen(of device: SimDevice, deep: Bool) async throws -> UIScreen
}

struct UIError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}
