import AppKit
import ApplicationServices

/// Reads and drives a simulator through the accessibility elements Simulator.app exposes on the
/// Mac. Nothing moves the pointer or takes focus, so several simulators can be driven at once.
struct AccessibilitySimulatorUI: SimulatorUI {
    private static let simulatorBundle = "com.apple.iphonesimulator"

    func screen(of device: SimDevice) async throws -> UIScreen {
        guard AXIsProcessTrusted() else {
            throw UIError(message: "No Accessibility permission. Allow the app your commands run in "
                + "(Terminal, iTerm, your editor or agent app) in System Settings → Privacy & Security → Accessibility.")
        }
        // A new window, or an app that just launched, takes a moment to describe itself.
        var problem = "Simulator.app shows no window for \(device.name)."
        for attempt in 0..<30 {
            if let application = try await simulator() {
                if let window = window(of: device, in: application) {
                    let screen = AccessibilityScreen(window: window)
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

    static func area(of element: AXUIElement) -> CGFloat {
        var size = CGSize.zero
        guard let value = value(kAXSizeAttribute, of: element) else { return 0 }
        AXValueGetValue(value as! AXValue, .cgSize, &size)
        return size.width * size.height
    }
}

/// Immutable after `init`; the Accessibility API can be called from any thread.
private final class AccessibilityScreen: UIScreen, @unchecked Sendable {
    let elements: [UIElement]
    private let handles: [AXUIElement]

    init(window: AXUIElement) {
        // The device's screen is the big group; the rest is the window's chrome.
        let screen = AXAttribute.elements(kAXChildrenAttribute, of: window)
            .filter { AXAttribute.text(kAXRoleAttribute, of: $0) == kAXGroupRole }
            .max { AXAttribute.area(of: $0) < AXAttribute.area(of: $1) }
        var elements: [UIElement] = []
        var handles: [AXUIElement] = []
        func walk(_ node: AXUIElement, depth: Int) {
            for child in AXAttribute.elements(kAXChildrenAttribute, of: node) where elements.count < 500 {
                if let element = Self.describe(child) {
                    elements.append(element)
                    handles.append(child)
                }
                if depth < 40 { walk(child, depth: depth + 1) }
            }
        }
        if let screen { walk(screen, depth: 0) }
        self.elements = elements
        self.handles = handles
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
        if kind == .field || kind == .toggle || kind == .slider {
            return UIElement(kind: kind, label: label, value: value, identifier: identifier)
        }
        // Static text often carries its words as the value.
        if label.isEmpty { label = value }
        guard !label.isEmpty || !identifier.isEmpty else { return nil }
        return UIElement(kind: kind, label: label, value: label == value ? "" : value, identifier: identifier)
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
