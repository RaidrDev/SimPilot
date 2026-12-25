import Foundation

/// Something wasn't where it was expected. It carries the screen, so whoever asked can see why
/// without asking again.
struct ScreenError: LocalizedError {
    let message: String
    let elements: [UIElement]

    var errorDescription: String? {
        let rows = UIDriver.rows(elements)
        let shown = rows.prefix(30).joined(separator: "\n")
        let rest = rows.count > 30 ? "\n… \(rows.count - 30) more: `simpilot look`" : ""
        return "\(message)\nOn screen:\n\(shown)\(rest)"
    }
}

/// Looking at a screen and acting on it, answering with what changed.
struct UIDriver: Sendable {
    let ui: SimulatorUI
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private static let step = Duration.milliseconds(250)

    static func rows(_ elements: [UIElement]) -> [String] {
        elements.enumerated().map { "@\($0.offset + 1) \($0.element.description)" }
    }

    /// The screen as it is now, and where `target` is on it.
    func find(_ target: String, on device: SimDevice, seen: [UIElement]) async throws -> (UIScreen, Int) {
        let screen = try await ui.screen(of: device)
        do {
            return (screen, try Self.resolve(target, in: screen.elements, seen: seen, acting: true))
        } catch let error as UIError {
            throw ScreenError(message: error.message, elements: screen.elements)
        }
    }

    /// Finds `@3`, `#identifier`, an exact label, then a label containing the text.
    /// `seen` is the screen the caller last read: `@3` means its third element, wherever it is now.
    /// With `acting`, part of a label only names a control: a sentence that happens to hold the
    /// word is not what the caller meant to touch.
    static func resolve(
        _ target: String, in elements: [UIElement], seen: [UIElement], acting: Bool = false
    ) throws -> Int {
        if target.hasPrefix("@"), let number = Int(target.dropFirst()) {
            guard seen.indices.contains(number - 1) else {
                throw UIError(message: "There is no \(target). Run `simpilot look`.")
            }
            let wanted = seen[number - 1]
            // The same thing, even if its value moved on.
            let same = elements.indices.filter {
                elements[$0].kind == wanted.kind && elements[$0].identifier == wanted.identifier
                    && elements[$0].label == wanted.label
            }
            if same.contains(number - 1) { return number - 1 }
            guard same.count == 1 else {
                throw UIError(message: "\(target) is no longer on screen. Run `simpilot look`.")
            }
            return same[0]
        }
        let matchers: [(UIElement) -> Bool] = if target.hasPrefix("#") {
            [{ $0.identifier == String(target.dropFirst()) }]
        } else {
            [
                { $0.label == target },
                { $0.identifier == target },
                // An empty field shows its placeholder as its value.
                { $0.kind == .field && $0.value == target },
                { $0.label.caseInsensitiveCompare(target) == .orderedSame },
                {
                    $0.label.localizedCaseInsensitiveContains(target)
                        && !(acting && [.text, .heading, .image, .other].contains($0.kind))
                },
            ]
        }
        for matches in matchers {
            var found = elements.indices.filter { matches(elements[$0]) }
            // A button and the text inside it share a label: the control is the one meant.
            let controls = found.filter { ![.text, .heading, .image, .other].contains(elements[$0].kind) }
            if !controls.isEmpty { found = controls }
            if found.count == 1 { return found[0] }
            if found.count > 1 {
                let list = found.prefix(8).map { "@\($0 + 1) \(elements[$0].description)" }
                throw UIError(message: "“\(target)” matches several: \(list.joined(separator: ", ")). "
                    + "Run `simpilot look` and use @n.")
            }
        }
        let covered = elements.contains { $0.label == UIElement.keyboardShown }
        throw UIError(message: "Nothing on screen matches “\(target)”."
            + (covered ? " The keyboard covers part of the screen: `simpilot submit` closes it." : ""))
    }

    /// The screen once two reads in a row agree, or after about five seconds.
    func settled(_ device: SimDevice) async throws -> UIScreen {
        var previous = try await ui.screen(of: device)
        for _ in 0..<20 {
            try await pause(Self.step)
            let current = try await ui.screen(of: device)
            let same = current.elements == previous.elements
            previous = current
            if same { break }
        }
        return previous
    }

    /// The first screen where `target` is there (holding `value`, when given), or gone.
    func wait(
        for target: String, gone: Bool, value: String? = nil, enabled: Bool? = nil, on device: SimDevice,
        seconds: Double
    ) async throws -> [UIElement] {
        func has(_ elements: [UIElement]) -> Bool {
            do {
                let index = try Self.resolve(target, in: elements, seen: elements)
                return (value == nil || elements[index].value == value)
                    && (enabled == nil || elements[index].enabled == enabled)
            } catch {
                // Several matches still means it is there.
                return value == nil && enabled == nil
                    && (error as? UIError)?.message.contains("matches several") == true
            }
        }
        let attempts = max(1, Int(seconds / 0.25))
        // Reads take time of their own, so the clock decides too.
        let deadline = ContinuousClock.now + .seconds(seconds)
        var elements: [UIElement] = []
        for attempt in 0...attempts {
            elements = try await ui.screen(of: device).elements
            if has(elements) != gone { return elements }
            if ContinuousClock.now >= deadline { break }
            if attempt < attempts { try await pause(Self.step) }
        }
        var message = gone
            ? "“\(target)” is still there after \(seconds.formatted()) s."
            : "“\(target)” did not appear in \(seconds.formatted()) s."
        let found = try? Self.resolve(target, in: elements, seen: elements)
        if !gone, let found {
            let element = elements[found]
            if let value, element.value != value {
                message = "“\(target)” holds “\(element.value)”, not “\(value)”."
            } else if let enabled, element.enabled != enabled {
                message = "“\(target)” is \(element.enabled ? "enabled" : "disabled"), "
                    + "not \(enabled ? "enabled" : "disabled")."
            }
        } else if !gone, elements.contains(where: { $0.label == UIElement.keyboardShown }) {
            message += " The keyboard covers part of the screen: `simpilot submit` closes it."
        }
        throw ScreenError(message: message, elements: elements)
    }

    /// Only the differences, unless so much changed that the new screen is shorter to read.
    static func changes(from old: [UIElement], to new: [UIElement]) -> [String] {
        var remaining = old.map(\.description)
        var added: [String] = []
        for (index, element) in new.enumerated() {
            if let match = remaining.firstIndex(of: element.description) {
                remaining.remove(at: match)
            } else {
                added.append("+ @\(index + 1) \(element.description)")
            }
        }
        if added.isEmpty, remaining.isEmpty { return ["(no visible change)"] }
        if added.count + remaining.count > max(12, new.count) {
            return ["(new screen)"] + rows(new)
        }
        // Whatever stayed may now have another number.
        let before = old.map(\.description), after = new.map(\.description)
        let moved = before.indices.contains { index in
            let row = before[index]
            return before.filter { $0 == row }.count == 1 && after.firstIndex(of: row).map { $0 != index } == true
        }
        return remaining.map { "- \($0)" } + added
            + (moved ? ["(numbers have shifted: `look` before using @n)"] : [])
    }
}
