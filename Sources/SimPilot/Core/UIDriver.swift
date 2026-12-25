import Foundation

/// Looking at a screen and acting on it, answering with what changed.
struct UIDriver: Sendable {
    let ui: SimulatorUI
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private static let step = Duration.milliseconds(250)

    static func rows(_ elements: [UIElement]) -> [String] {
        elements.enumerated().map { "@\($0.offset + 1) \($0.element.description)" }
    }

    /// So little is listed that there is probably more to find.
    static func isSparse(_ elements: [UIElement]) -> Bool {
        elements.filter { $0.kind != .other }.count < 4
    }

    /// The screen as it is now, read deeply when asked to or when it looks empty.
    func read(_ device: SimDevice, deep: Bool = false) async throws -> UIScreen {
        let screen = try await ui.screen(of: device, deep: deep)
        guard !deep, Self.isSparse(screen.elements) else { return screen }
        return try await ui.screen(of: device, deep: true)
    }

    /// The screen that has `target`, looking deeper if the tree doesn't show it.
    func find(_ target: String, on device: SimDevice, seen: [UIElement]) async throws -> (UIScreen, Int, deep: Bool) {
        let screen = try await ui.screen(of: device, deep: false)
        do {
            return (screen, try Self.resolve(target, in: screen.elements, seen: seen), false)
        } catch let error as UIError where !error.message.contains("matches several") {
            let deeper = try await ui.screen(of: device, deep: true)
            return (deeper, try Self.resolve(target, in: deeper.elements, seen: seen), true)
        }
    }

    /// Finds `@3`, `#identifier`, an exact label, then a label containing the text.
    /// `seen` is the screen the caller last read: `@3` means its third element, wherever it is now.
    static func resolve(_ target: String, in elements: [UIElement], seen: [UIElement]) throws -> Int {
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
                { $0.label.localizedCaseInsensitiveContains(target) },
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
        throw UIError(message: "Nothing on screen matches “\(target)”.")
    }

    /// The screen once two reads in a row agree, or after about five seconds.
    func settled(_ device: SimDevice, deep: Bool = false) async throws -> [UIElement] {
        var previous = try await ui.screen(of: device, deep: false).elements
        for _ in 0..<20 {
            try await pause(Self.step)
            let current = try await ui.screen(of: device, deep: false).elements
            let same = current == previous
            previous = current
            if same { break }
        }
        guard deep || Self.isSparse(previous) else { return previous }
        return try await ui.screen(of: device, deep: true).elements
    }

    /// The first screen where `target` is there, or gone.
    func wait(for target: String, gone: Bool, on device: SimDevice, seconds: Double) async throws -> [UIElement] {
        func has(_ elements: [UIElement]) -> Bool {
            do {
                _ = try Self.resolve(target, in: elements, seen: elements)
                return true
            } catch {
                // Several matches still means it is there.
                return (error as? UIError)?.message.contains("matches several") == true
            }
        }
        let attempts = max(1, Int(seconds / 0.25))
        for attempt in 0...attempts {
            var elements = try await ui.screen(of: device, deep: false).elements
            // Deep reads are slow: now and then while it is missing, and before calling it gone.
            if !has(elements), gone || attempt % 8 == 4 || attempt == attempts {
                elements = try await ui.screen(of: device, deep: true).elements
            }
            if has(elements) != gone { return elements }
            if attempt < attempts { try await pause(Self.step) }
        }
        throw UIError(message: gone
            ? "“\(target)” is still there after \(seconds.formatted()) s."
            : "“\(target)” did not appear in \(seconds.formatted()) s.")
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
        return remaining.map { "- \($0)" } + added
    }
}
