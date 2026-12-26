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
    /// `anyway`: even if another element shares the spot.
    func press(_ index: Int, anyway: Bool) throws
    /// Replaces the field's text and fails if it then holds something else; with `rewrites`, that
    /// is only the warning returned.
    func setText(_ text: String, at index: Int, anyway: Bool, rewrites: Bool) throws -> String?
    /// Presses the keyboard's return key, whatever it says.
    func submit() throws
    /// Presses it only if the keyboard is still on the field last typed in, and says whether it did.
    func submitTyped() throws -> Bool
    /// Scrolls the page that holds the element, or the screen's main scroll view.
    func scroll(_ direction: ScrollDirection, at index: Int?) throws
    /// The bundle the screen belongs to, when known; empty otherwise.
    var app: String { get }
}

extension UIScreen {
    var app: String { "" }
    func submitTyped() throws -> Bool {
        try submit()
        return true
    }
}

/// Reads simulators' screens. Behind a protocol so tests need no Simulator.
protocol SimulatorUI: Sendable {
    /// Gets ready before an app is closed or launched: starts what reads the screen, and leaves
    /// the app in front the way a person would, so it isn't killed with work unsaved.
    func prepare(_ device: SimDevice, closing: String?) async throws
    func screen(of device: SimDevice) async throws -> UIScreen
    /// Lets go of a simulator that is being given back.
    func stop(udid: String)
}

extension SimulatorUI {
    func prepare(_ device: SimDevice, closing: String?) async throws {}
    /// `prepare` before closing or launching an app. A runner that can't run doesn't stand in the
    /// way; an app seen to stay in front does.
    func leaveApp(_ closing: String?, on device: SimDevice) async throws {
        do { try await prepare(device, closing: closing) }
        catch let error as StillInFront { throw error }
        catch {}
    }
    func stop(udid: String) {}
}

/// The app could not be sent to the background, so closing it could lose what it has not saved.
struct StillInFront: LocalizedError {
    let errorDescription: String? = "The app stayed in front, so it was not closed: it may not have saved. "
        + "Run the command again."
}

struct UIError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}
