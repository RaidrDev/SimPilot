import AppKit
import ApplicationServices

/// Reads and drives a simulator through the accessibility elements Simulator.app exposes on the
/// Mac. Nothing moves the pointer or takes focus, so several simulators can be driven at once.
struct AccessibilitySimulatorUI: SimulatorUI {
    private static let simulatorBundle = "com.apple.iphonesimulator"

    func screen(of device: SimDevice, deep: Bool) async throws -> UIScreen {
        guard AXIsProcessTrusted() else {
            throw UIError(message: "No Accessibility permission. Allow the app your commands run in "
                + "(Terminal, iTerm, your editor or agent app) in System Settings → Privacy & Security → Accessibility.")
        }
        // A new window, or an app that just launched, takes a moment to describe itself.
        var problem = "Simulator.app shows no window for \(device.name). This can happen while its window is "
            + "on another Space (an app in full screen) or the Mac is locked; `screenshot` still works."
        for attempt in 0..<30 {
            if let application = try await simulator() {
                if let window = window(of: device, in: application) {
                    let screen = AccessibilityScreen(window: window, application: application, deep: deep)
                    if !screen.elements.isEmpty { return screen }
                    problem = "The screen of \(device.name) has no accessibility elements."
                }
            }
            if attempt < 29 { try await Task.sleep(for: .milliseconds(200)) }
        }
        throw UIError(message: problem)
    }

    private func simulator() async throws -> AXUIElement? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.simulatorBundle).first {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 3)
            return element
        }
        // In the background: the person at the Mac keeps their focus.
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-b", Self.simulatorBundle]
        try open.run()
        open.waitUntilExit()
        return nil
    }

    private func window(of device: SimDevice, in application: AXUIElement) -> AXUIElement? {
        let windows = AXAttribute.elements(kAXWindowsAttribute, of: application)
        let titled = windows.map { ($0, AXAttribute.text(kAXTitleAttribute, of: $0)) }
        return titled.first { $0.1 == "\(device.name) – \(device.runtimeName)" }?.0
            ?? titled.first { $0.1 == device.name }?.0
    }
}

private enum AXAttribute {
    static func value(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    static func text(_ name: String, of element: AXUIElement) -> String {
        switch value(name, of: element) {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        default: ""
        }
    }

    static func elements(_ name: String, of element: AXUIElement) -> [AXUIElement] {
        value(name, of: element) as? [AXUIElement] ?? []
    }

    static func actions(of element: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyActionNames(element, &names)
        return names as? [String] ?? []
    }

    static func frame(of element: AXUIElement) -> CGRect {
        var origin = CGPoint.zero
        var size = CGSize.zero
        if let value = value(kAXPositionAttribute, of: element) { AXValueGetValue(value as! AXValue, .cgPoint, &origin) }
        if let value = value(kAXSizeAttribute, of: element) { AXValueGetValue(value as! AXValue, .cgSize, &size) }
        return CGRect(origin: origin, size: size)
    }

    static func area(of element: AXUIElement) -> CGFloat {
        let size = frame(of: element).size
        return size.width * size.height
    }
}

/// Asks which element of one window is at a point. Simulator answers for whatever window is on
/// top there, so only one process on the Mac asks at a time, the window is raised when another
/// covers it, and answers from other windows are dropped.
private final class PointQuery {
    private let window: AXUIElement
    private let application: AXUIElement
    private var lock: Int32 = -1
    private var raised = false

    init(window: AXUIElement, application: AXUIElement) {
        self.window = window
        self.application = application
    }

    deinit {
        if lock >= 0 { close(lock) }
    }

    func element(at point: CGPoint) -> AXUIElement? {
        if lock < 0 {
            lock = open(FileManager.default.temporaryDirectory.appendingPathComponent("simpilot-sweep.lock").path,
                        O_CREAT | O_RDWR, 0o600)
            if lock >= 0 { flock(lock, LOCK_EX) }
        }
        var hit = answer(at: point)
        if !raised, let other = hit, !belongs(other) {
            // This doesn't bring Simulator forward or take anyone's focus.
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            raised = true
            hit = answer(at: point)
        }
        return hit.flatMap { belongs($0) ? $0 : nil }
    }

    private func answer(at point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hit)
        return hit
    }

    private func belongs(_ element: AXUIElement) -> Bool {
        AXAttribute.value(kAXWindowAttribute, of: element).map { CFEqual($0, window) } ?? false
    }
}

/// Immutable after `init`; the Accessibility API can be called from any thread.
private final class AccessibilityScreen: UIScreen, @unchecked Sendable {
    let elements: [UIElement]
    private let handles: [AXUIElement]
    private let returnKey: AXUIElement?

    init(window: AXUIElement, application: AXUIElement, deep: Bool) {
        // The device's screen; the rest is the window's chrome.
        let groups = AXAttribute.elements(kAXChildrenAttribute, of: window)
            .filter { AXAttribute.text(kAXRoleAttribute, of: $0) == kAXGroupRole }
        let screen = groups.first { AXAttribute.text(kAXSubroleAttribute, of: $0) == "iOSContentGroup" }
            ?? groups.max { AXAttribute.area(of: $0) < AXAttribute.area(of: $1) }
        var elements: [UIElement] = []
        var handles: [AXUIElement] = []
        var fromHitTest: Set<Int> = []
        let points = PointQuery(window: window, application: application)
        func walk(_ node: AXUIElement, depth: Int) {
            for child in AXAttribute.elements(kAXChildrenAttribute, of: node) where elements.count < 500 {
                if let element = Self.describe(child) {
                    elements.append(element)
                    handles.append(child)
                }
                // Tab bars and some toolbars list no children, but answer for each point.
                for hidden in Self.hidden(in: child, points: points) {
                    if let element = Self.describe(hidden) {
                        fromHitTest.insert(elements.count)
                        elements.append(element)
                        handles.append(hidden)
                    }
                }
                if depth < 40 { walk(child, depth: depth + 1) }
            }
        }
        if let screen { walk(screen, depth: 0) }
        if deep, let screen {
            for found in Self.sweep(screen, points: points) {
                if let element = Self.describe(found) {
                    fromHitTest.insert(elements.count)
                    elements.append(element)
                    handles.append(found)
                }
            }
        }
        // A bar under the keyboard answers with the keys on top of it, which are listed already.
        var listed = handles.indices.filter { !fromHitTest.contains($0) }.map { AXAttribute.frame(of: handles[$0]) }
        var repeated: [Int] = []
        for index in fromHitTest.sorted() {
            let frame = AXAttribute.frame(of: handles[index])
            if listed.contains(frame) { repeated.append(index) } else { listed.append(frame) }
        }
        for index in repeated.reversed() {
            elements.remove(at: index)
            handles.remove(at: index)
        }
        var returnKey: AXUIElement?
        if let keyboard = UIElement.keyboardRange(in: elements) {
            returnKey = keyboard.first {
                elements[$0].identifier == "Return" || elements[$0].identifier.hasSuffix(":")
            }.map { handles[$0] }
            elements.replaceSubrange(keyboard, with: [UIElement(kind: .other, label: "keyboard shown")])
            // Keeps one handle per element; the summary line can't be tapped to any effect.
            handles.removeSubrange(keyboard.lowerBound..<keyboard.upperBound)
        }
        self.elements = elements
        self.handles = handles
        self.returnKey = returnKey
    }

    private static func hidden(in element: AXUIElement, points: PointQuery) -> [AXUIElement] {
        guard AXAttribute.text(kAXRoleAttribute, of: element) == kAXGroupRole,
              !AXAttribute.text(kAXDescriptionAttribute, of: element).isEmpty,
              AXAttribute.elements(kAXChildrenAttribute, of: element).isEmpty
        else { return [] }
        let frame = AXAttribute.frame(of: element)
        // A bar: wide and low.
        guard frame.width > 200, frame.height > 20, frame.height < 120 else { return [] }
        var found: [AXUIElement] = []
        for step in 1..<20 {
            let point = CGPoint(x: frame.minX + frame.width * CGFloat(step) / 20, y: frame.midY)
            guard let hit = points.element(at: point), AXAttribute.text(kAXRoleAttribute, of: hit) != kAXGroupRole,
                  frame.insetBy(dx: -2, dy: -2).contains(AXAttribute.frame(of: hit)),
                  !found.contains(where: { CFEqual($0, hit) || AXAttribute.frame(of: $0) == AXAttribute.frame(of: hit) })
            else { continue }
            found.append(hit)
        }
        return found
    }

    /// Everything that answers somewhere on the device's screen, below the status bar.
    private static func sweep(_ screen: AXUIElement, points: PointQuery) -> [AXUIElement] {
        let frame = AXAttribute.frame(of: screen)
        let top = frame.minY + frame.height * 0.07
        var found: [AXUIElement] = []
        var y = top
        while y < frame.maxY {
            var x = frame.minX + frame.width * 0.04
            while x < frame.maxX {
                if let hit = points.element(at: CGPoint(x: x, y: y)),
                   AXAttribute.text(kAXRoleAttribute, of: hit) != kAXGroupRole,
                   AXAttribute.frame(of: hit).maxY > top, !found.contains(where: { CFEqual($0, hit) }) {
                    found.append(hit)
                }
                x += frame.width * 0.1
            }
            y += frame.height / 45
        }
        return found
    }

    func submit() throws {
        guard let returnKey else { throw UIError(message: "No keyboard with a return key is showing.") }
        try perform(kAXPressAction, on: returnKey)
    }

    /// Nil for the unnamed containers that only hold other things.
    private static func describe(_ element: AXUIElement) -> UIElement? {
        let role = AXAttribute.text(kAXRoleAttribute, of: element)
        var label = AXAttribute.text(kAXDescriptionAttribute, of: element)
        if label.isEmpty { label = AXAttribute.text(kAXTitleAttribute, of: element) }
        let value = AXAttribute.text(kAXValueAttribute, of: element)
        let identifier = AXAttribute.text("AXIdentifier", of: element)
        let kind: UIElement.Kind = switch role {
        case "AXButton", "AXLink", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem": .button
        case "AXStaticText": .text
        case "AXHeading": .heading
        case "AXTextField", "AXTextArea", "AXComboBox": .field
        case "AXCheckBox", "AXSwitch": .toggle
        case "AXSlider": .slider
        case "AXImage": .image
        default: .other
        }
        let enabled = (AXAttribute.value(kAXEnabledAttribute, of: element) as? Bool) ?? true
        if kind == .field || kind == .toggle || kind == .slider {
            return UIElement(kind: kind, label: label, value: value, identifier: identifier, enabled: enabled)
        }
        // Static text often carries its words as the value.
        if label.isEmpty { label = value }
        guard !label.isEmpty || !identifier.isEmpty else { return nil }
        return UIElement(
            kind: kind, label: label, value: label == value ? "" : value, identifier: identifier, enabled: enabled)
    }

    func press(_ index: Int) throws {
        try perform(kAXPressAction, on: handles[index])
    }

    func setText(_ text: String, at index: Int) throws {
        let handle = handles[index]
        AXUIElementSetAttributeValue(handle, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let result = AXUIElementSetAttributeValue(handle, kAXValueAttribute as CFString, text as CFString)
        guard result == .success else { throw UIError(message: "The field did not accept text (\(result.rawValue)).") }
    }

    func scroll(_ direction: ScrollDirection, at index: Int?) throws {
        let action = "AXScroll\(direction.rawValue.capitalized)ByPage"
        // Actions come named `Name:…`, so they are matched by the part that matters.
        func named(_ element: AXUIElement) -> String? {
            AXAttribute.actions(of: element).first { $0.contains(action) }
        }
        let candidates = index.map { [handles[$0]] } ?? handles
        guard let (handle, name) = candidates.lazy.compactMap({ handle in
            named(handle).map { (handle, $0) }
        }).first else { throw UIError(message: "Nothing here scrolls \(direction.rawValue).") }
        try perform(name, on: handle)
    }

    private func perform(_ action: String, on handle: AXUIElement) throws {
        let result = AXUIElementPerformAction(handle, action as CFString)
        guard result == .success else {
            throw UIError(message: "The screen changed or the element refused (\(result.rawValue)). Run `simpilot look` again.")
        }
    }
}
