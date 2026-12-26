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
    var selected = false
    /// A password field. Optional so that sessions saved without it still load.
    var secure: Bool?

    /// The line that stands for the software keyboard, as the runner reports it.
    static let keyboardShown = "keyboard shown"

    /// `button "Continue" #continue =1`
    var description: String {
        var parts = [kind.rawValue]
        if !label.isEmpty { parts.append("\"\(Self.oneLine(label))\"") }
        if !identifier.isEmpty, identifier != label { parts.append("#\(identifier)") }
        if !value.isEmpty { parts.append("=\"\(Self.oneLine(value))\"") }
        if !enabled { parts.append("(disabled)") }
        if selected { parts.append("(selected)") }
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
    /// The bundle the screen belongs to, when known; empty otherwise.
    var app: String { get }
}

extension UIScreen {
    var app: String { "" }
}

/// Reads simulators' screens. Behind a protocol so tests need no Simulator.
protocol SimulatorUI: Sendable {
    /// Gets ready before an app is closed or launched: starts what reads the screen, and leaves
    /// the app in front the way a person would, so it isn't killed with work unsaved.
    func prepare(_ device: SimDevice) async throws
    func screen(of device: SimDevice) async throws -> UIScreen
    /// Lets go of a simulator that is being given back.
    func stop(udid: String)
}

extension SimulatorUI {
    func prepare(_ device: SimDevice) async throws {}
    func stop(udid: String) {}
}

struct UIError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}
