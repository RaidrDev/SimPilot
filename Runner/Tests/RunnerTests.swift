import CryptoKit
import XCTest

/// One long test that answers `simpilot`: one JSON line in, one JSON line out, per connection.
final class RunnerTests: XCTestCase {
    /// Gives the simulator back when nobody has asked for anything in a while.
    private static let idleMinutes: Int32 = 30

    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    /// What the last screen came from: points are relative to it.
    private var front: XCUIApplication?
    /// The field last typed in.
    private var typed: XCUIElement?
    /// What it was known by and the app it was in, in case typing makes it anew.
    private var typedIdentity: FieldIdentity?
    private var typedApp: XCUIApplication?

    func testServe() throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        guard let portFile = environment["SIMPILOT_PORT_FILE"], let token = environment["SIMPILOT_TOKEN"],
              let udid = environment["SIMULATOR_UDID"]
        else { throw XCTSkip("Run by `simpilot`.") }
        let server = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                // Port 0: the system picks a free one.
                bind(server, $0, length) == 0 && listen(server, 4) == 0 && getsockname(server, $0, &length) == 0
            }
        }
        XCTAssertTrue(ready)
        try String(UInt16(bigEndian: address.sin_port)).write(toFile: portFile, atomically: true, encoding: .utf8)
        defer { close(server) }

        while true {
            var waiting = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
            guard poll(&waiting, 1, Self.idleMinutes * 60_000) > 0 else { return }
            let client = accept(server, nil, nil)
            defer { close(client) }
            // Somebody who connects and says nothing must not hold up everybody else.
            var patience = timeval(tv_sec: 5, tv_usec: 0)
            let size = socklen_t(MemoryLayout<timeval>.size)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &patience, size)
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &patience, size)
            let deadline = Date().addingTimeInterval(15)
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while !data.contains(0x0A), data.count < 1_000_000, Date() < deadline {
                let count = read(client, &buffer, buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            // Anything that isn't a request of ours is dropped.
            guard let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let command = request["command"] as? String
            else { continue }
            // Any process on the Mac can reach this port: only the one that started the runner knows
            // the token. `ping` proves to it that this is that runner, without saying the token.
            let authorized = request["token"] as? String == token
            let result: [String: Any] = if command == "ping" {
                Self.identity(token: token, nonce: request["nonce"] as? String ?? "", udid: udid)
            } else if authorized {
                handle(command, request)
            } else {
                ["error": "Not authorized."]
            }
            var answer = (try? JSONSerialization.data(withJSONObject: result)) ?? Data()
            answer.append(0x0A)
            answer.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let count = write(client, bytes.baseAddress! + sent, bytes.count - sent)
                    guard count > 0 else { break }
                    sent += count
                }
            }
            if command == "quit", authorized { return }
        }
    }

    private static func identity(token: String, nonce: String, udid: String) -> [String: Any] {
        let key = SymmetricKey(data: Data(token.utf8))
        let proof = HMAC<SHA256>.authenticationCode(for: Data("\(nonce)|\(udid)".utf8), using: key)
        // Raised with `RunnerEndpoint.version` when what is asked or answered changes.
        return ["version": 5, "udid": udid, "proof": proof.map { String(format: "%02x", $0) }.joined()]
    }

    private func handle(_ command: String, _ request: [String: Any]) -> [String: Any] {
        let number = { (key: String) in (request[key] as? NSNumber)?.doubleValue ?? 0 }
        func point(_ x: Double, _ y: Double) -> XCUICoordinate {
            (front ?? springboard).coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
        }
        switch command {
        case "screen":
            return screen(apps: request["apps"] as? [String] ?? [])
        case "activate":
            XCUIApplication(bundleIdentifier: request["app"] as? String ?? "").activate()
        case "tap":
            let place = CGPoint(x: number("x"), y: number("y"))
            if isCovered(request["label"] as? String ?? "", at: place) { return ["covered": true] }
            point(number("x"), number("y")).tap()
        case "type":
            return type(request)
        case "submitTyped":
            return ["pressed": submitTyped()]
        case "submit":
            guard let app = front, app.keyboards.firstMatch.exists else { return ["error": "No keyboard is showing."] }
            app.typeText("\n")
        case "drag":
            point(number("x"), number("y"))
                .press(forDuration: 0.05, thenDragTo: point(number("toX"), number("toY")))
        case "leave":
            return ["left": leave(request["apps"] as? [String] ?? [])]
        case "ping", "quit":
            break
        default:
            return ["error": "Unknown request “\(command)”."]
        }
        return [:]
    }

    /// Whether something lies on top of the element, so that a tap would land on that instead.
    private func isCovered(_ label: String, at place: CGPoint) -> Bool {
        guard let app = front, !label.isEmpty else { return false }
        let named = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
        let here = named.allElementsBoundByIndex.filter { $0.frame.contains(place) }
        // The same words may name a control and the text inside it: one that can be hit will do.
        return !here.isEmpty && !here.contains(where: \.isHittable)
    }

    /// Empties the field, types, and answers with what it then holds, unless it is a password.
    private func type(_ request: [String: Any]) -> [String: Any] {
        let number = { (key: String) in (request[key] as? NSNumber)?.doubleValue ?? 0 }
        let middle = CGPoint(x: number("x"), y: number("y"))
        let end = CGPoint(x: number("endX"), y: number("y"))
        let text = request["text"] as? String ?? ""
        let rewrites = request["rewrites"] as? Bool == true
        // Tapping a covered field would press whatever lies on it.
        if isFieldCovered(at: middle) { return ["covered": true] }
        // Held on to as itself: the form may move when the keyboard comes up.
        let field = fields().first { $0.frame.contains(middle) }
        func tap(_ place: CGPoint) {
            (front ?? springboard).coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: place.x, dy: place.y)).tap()
        }
        tap(middle)
        // Some fields only take focus where their text is.
        if !keyboard(within: 1) { tap(end) }
        guard let app = front, keyboard(within: 3) else {
            return ["error": "No keyboard came up: is that a text field, or does something lie on top of it?"]
        }
        // The keyboard may still belong to the field typed in before.
        if !hasFocus(field, tappedAt: [middle, end]) {
            return ["error": "That field did not take the focus, so nothing was typed."]
        }
        guard let field, let before = current(field, in: app) else {
            return ["error": "That field could not be read, so nothing was typed."]
        }
        typed = field
        typedIdentity = Self.identity(of: before)
        typedApp = app
        let placeholder = before.placeholderValue ?? ""
        let empty = { (value: String) in value.isEmpty || value == placeholder }
        // Selecting everything reaches text that doesn't fit, wherever the cursor is. The first
        // shortcut after a screen appears is sometimes ignored, and a few fields always ignore it:
        // for those, to the end of the text and back.
        var left: String? = Self.value(of: before)
        for attempt in 0..<3 {
            if attempt < 2 {
                app.typeKey("a", modifierFlags: .command)
                app.typeText(XCUIKeyboardKey.delete.rawValue)
            } else {
                app.typeKey(.downArrow, modifierFlags: .command)
                app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: left?.count ?? 0))
            }
            left = wait(for: field, in: app, until: empty)
            if left.map(empty) != false { break }
        }
        // Gone before anything was typed, as a field that is made anew once empty. With nothing to
        // type, being empty is all that was asked.
        guard let left, current(field, in: app) != nil else {
            if text.isEmpty, let identity = typedIdentity, isEmptied(identity, in: app) { return [:] }
            return ["vanished": true]
        }
        if !empty(left), !rewrites { return ["error": "That field could not be emptied, so nothing was typed."] }
        app.typeText(text)
        // A password reads as dots: emptying it first is all that can be made sure of. A field that
        // took the app somewhere else when filled, such as a code, has nothing to read either.
        guard before.elementType != .secureTextField,
              let value = wait(for: field, in: app, until: { $0 == text || text.isEmpty && empty($0) })
        else { return [:] }
        return ["value": value, "placeholder": placeholder]
    }

    /// Presses return only if it goes to the field typed in, or to that field made anew: whatever
    /// else took the focus, such as the next screen or an alert, must not get it.
    private func submitTyped() -> Bool {
        guard let app = typedApp, let field = typed, let identity = typedIdentity,
              app.state == .runningForeground, app.keyboards.firstMatch.exists,
              // The system's alert lies over the app, unless that alert is where it was typed.
              app === springboard || !springboard.alerts.firstMatch.exists
        else { return false }
        // Under an alert of the app's own, only a field in the alert can take it.
        let alert = app.alerts.firstMatch
        let focused = (alert.exists ? alert : app).descendants(matching: .any)
            .matching(NSPredicate(format: "hasKeyboardFocus == true"))
            .allElementsBoundByIndex.compactMap { try? $0.snapshot() }
            .map { (identity: Self.identity(of: $0), frame: $0.frame) }
        let there = field.exists
        guard identity.takesReturn(at: there ? field.frame : nil, hittable: there && field.isHittable, focused: focused)
        else { return false }
        app.typeText("\n")
        return true
    }

    /// Whether the field that left when emptied is back, empty; it may take a moment.
    private func isEmptied(_ identity: FieldIdentity, in app: XCUIApplication) -> Bool {
        let end = Date().addingTimeInterval(1)
        repeat {
            guard app.state == .runningForeground else { return false }
            let found = fields().compactMap { try? $0.snapshot() }.map {
                let value = Self.value(of: $0)
                return (identity: Self.identity(of: $0), empty: value.isEmpty || value == $0.placeholderValue)
            }
            if identity.isEmptied(among: found) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < end
        return false
    }

    private static func identity(of field: any XCUIElementSnapshot) -> FieldIdentity {
        FieldIdentity(identifier: field.identifier, label: field.label, placeholder: field.placeholderValue)
    }

    /// The field as it is now; nil once it or the app is gone. Asking a missing element for its
    /// value fails the test, and with it the runner.
    private func current(_ field: XCUIElement, in app: XCUIApplication) -> (any XCUIElementSnapshot)? {
        guard app.state == .runningForeground, field.exists else { return nil }
        return try? field.snapshot()
    }

    private static func value(of field: any XCUIElementSnapshot) -> String {
        field.value.map { "\($0)" } ?? ""
    }

    /// The field's text once `done`, or after a second; nil once there is no field to read.
    private func wait(for field: XCUIElement, in app: XCUIApplication, until done: (String) -> Bool) -> String? {
        let deadline = Date().addingTimeInterval(1)
        while true {
            guard let now = current(field, in: app) else { return nil }
            let value = Self.value(of: now)
            if done(value) || Date() >= deadline { return value }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// Sends each app to the background the way a person would, so it saves what it has. Right
    /// after it starts, XCTest doesn't yet know which app is in front, so each is brought there
    /// first and then seen to reach the background. Pressing home is sometimes ignored then;
    /// bringing the home screen forward does the same.
    private func leave(_ apps: [String]) -> Bool {
        apps.allSatisfy { bundle in
            let app = XCUIApplication(bundleIdentifier: bundle)
            // Not running is as good: there is nothing left to save.
            func left() -> Bool {
                let end = Date().addingTimeInterval(2)
                repeat {
                    if [.runningBackground, .runningBackgroundSuspended, .notRunning].contains(app.state) {
                        return true
                    }
                    Thread.sleep(forTimeInterval: 0.1)
                } while Date() < end
                return false
            }
            for _ in 0..<2 {
                app.activate()
                guard app.wait(for: .runningForeground, timeout: 5) else { continue }
                XCUIDevice.shared.press(.home)
                if left() { return true }
                springboard.activate()
                if left() { return true }
            }
            return false
        }
    }

    private func fields() -> [XCUIElement] {
        guard let app = front else { return [] }
        return [app.textFields, app.secureTextFields, app.searchFields, app.textViews]
            .flatMap(\.allElementsBoundByAccessibilityElement)
    }

    /// Whether the keyboard types into the field that was tapped. Both are read where they are
    /// now; the points tapped only stand in when the field can't be found again.
    private func hasFocus(_ field: XCUIElement?, tappedAt points: [CGPoint]) -> Bool {
        guard let app = front else { return false }
        let holders = app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true"))
        let end = Date().addingTimeInterval(1)
        repeat {
            let focused = holders.allElementsBoundByIndex.map(\.frame)
            // Nothing says it has the focus: there is nothing to go by.
            if focused.isEmpty { return true }
            if let field, field.exists {
                let frame = field.frame
                if focused.contains(where: {
                    frame.contains(CGPoint(x: $0.midX, y: $0.midY)) || $0.contains(CGPoint(x: frame.midX, y: frame.midY))
                }) { return true }
            } else if focused.contains(where: { frame in points.contains { frame.contains($0) } }) {
                return true
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < end
        return false
    }

    private func isFieldCovered(at place: CGPoint) -> Bool {
        let here = fields().filter { $0.frame.contains(place) }
        return !here.isEmpty && !here.contains(where: \.isHittable)
    }

    /// `waitForExistence` looks only once a second; typing is too common for that.
    private func keyboard(within seconds: Double) -> Bool {
        guard let app = front else { return false }
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if app.keyboards.firstMatch.exists { return true }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < end
        return false
    }

    /// The system's alert when there is one, since nothing else can be touched; else the app in front.
    private func screen(apps: [String]) -> [String: Any] {
        var source = springboard
        var root: XCUIElement = springboard
        var app = ""
        if springboard.alerts.firstMatch.exists {
            root = springboard.alerts.firstMatch
        } else if let found = apps.lazy.map({ ($0, XCUIApplication(bundleIdentifier: $0)) })
            .first(where: { $0.1.state == .runningForeground }) {
            (app, source) = found
            root = source
        }
        front = source
        guard let snapshot = try? root.snapshot() else { return ["error": "The screen could not be read."] }
        var reader = Reader(screen: source.frame)
        reader.read(snapshot)
        return ["app": app, "elements": reader.elements,
                "screen": [Double(source.frame.width), Double(source.frame.height)]]
    }
}

/// Turns the accessibility tree into the short list a person would name.
private struct Reader {
    let screen: CGRect
    var elements: [[String: Any]] = []
    private var keyboardTop = CGFloat.infinity
    private var count = 0

    init(screen: CGRect) {
        self.screen = screen
    }

    mutating func read(_ root: any XCUIElementSnapshot) {
        // The strip of word suggestions above the keyboard covers as much as the keyboard does.
        keyboardTop = [Self.find(root) { $0.elementType == .keyboard },
                       Self.find(root) { $0.identifier == "SystemInputAssistantView" }]
            .compactMap { $0?.frame }.filter { $0.height > 0 }.map(\.minY).min() ?? .infinity
        walk(root, within: [], inBar: false, panes: [], pane: nil)
        if keyboardTop != .infinity {
            elements.append(["kind": "other", "label": "keyboard shown"])
        }
    }

    private static func find(
        _ node: any XCUIElementSnapshot, where matches: @escaping (any XCUIElementSnapshot) -> Bool
    ) -> (any XCUIElementSnapshot)? {
        if matches(node) { return node }
        return node.children.lazy.compactMap { find($0, where: matches) }.first
    }

    /// `within`: the controls the node is part of. `inBar`: bars are drawn over what scrolls.
    /// `panes`: the scrolling containers it is in, the innermost of which is `pane`.
    private mutating func walk(
        _ node: any XCUIElementSnapshot, within: [Int], inBar: Bool, panes: [Int], pane: CGRect?
    ) {
        // The keyboard and the word suggestions above it: typing doesn't go through them.
        if node.elementType == .keyboard || node.identifier == "SystemInputAssistantView" { return }
        let kind: String = switch node.elementType {
        case .button, .link, .menuItem, .radioButton, .popUpButton, .menuButton, .tab: "button"
        case .staticText: "text"
        case .textField, .secureTextField, .searchField, .textView: "field"
        case .switch, .toggle, .checkBox: "switch"
        case .slider: "slider"
        case .image: "image"
        case .navigationBar: "heading"
        default: "other"
        }
        let control = ["button", "field", "switch", "slider"].contains(kind)
        count += 1
        let number = count
        let bar = inBar || [.navigationBar, .tabBar, .toolbar].contains(node.elementType)
        add(node, kind: kind, control: control, number: number, within: within, inBar: bar, panes: panes, pane: pane)
        let scrolls = [.scrollView, .table, .collectionView].contains(node.elementType)
        for child in node.children {
            walk(child, within: control ? within + [number] : within, inBar: bar,
                 panes: scrolls ? panes + [number] : panes, pane: scrolls ? node.frame : pane)
        }
    }

    private mutating func add(
        _ node: any XCUIElementSnapshot, kind: String, control: Bool, number: Int, within: [Int], inBar: Bool,
        panes: [Int], pane: CGRect?
    ) {
        let inControl = !within.isEmpty
        let frame = node.frame
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        // Off screen, or under the keyboard: it can't be touched.
        guard screen.contains(centre), centre.y < keyboardTop,
              node.elementType != .application, node.elementType != .tabBar
        else { return }
        // What a control is made of says nothing more than the control.
        guard !inControl || control else { return }

        var label = node.label
        if label.isEmpty { label = node.title }
        var value = node.value.map { "\($0)" } ?? ""
        let identifier = node.identifier
        // An unnamed navigation bar is identified by a class name, which means nothing.
        if kind == "heading", label.isEmpty, !identifier.hasPrefix("_Tt") { label = identifier }
        if kind == "field" {
            // A field is known by its placeholder, which an empty one also reports as its value.
            let placeholder = node.placeholderValue ?? ""
            if value == placeholder { value = "" }
            if label.isEmpty { label = placeholder }
        }
        if label == value, kind != "field" { value = "" }
        // A symbol's name lent to its button (“cart”, “checkmark”) comes and goes: not one to rely on.
        let borrowed = kind == "button" && node.children.contains {
            $0.elementType == .image && ($0.identifier == identifier || $0.identifier.hasPrefix(identifier + "."))
        }
        if kind == "text" || kind == "other", label.isEmpty { (label, value) = (value, "") }

        switch kind {
        case "image", "other":
            // Unnamed decoration, and scroll bars (“0 %”).
            guard !label.isEmpty, value.range(of: "^[0-9]+\\s?%$", options: .regularExpression) == nil
            else { return }
        case "field", "switch", "slider":
            if inControl, label.isEmpty, identifier.isEmpty { return }
        default:
            guard !label.isEmpty || !identifier.isEmpty && !identifier.hasPrefix("_Tt") else { return }
        }
        // Web pages describe one thing twice, nested.
        if kind == "text" || kind == "other" || kind == "image", elements.contains(where: {
            $0["label"] as? String == label && abs(($0["y"] as? Double ?? -99) - Double(centre.y)) < 4
        }) { return }

        // And toolbars wrap each button in something with its name.
        if control {
            elements.removeAll {
                $0["kind"] as? String == "other" && $0["label"] as? String == label
                    && abs(($0["y"] as? Double ?? -99) - Double(centre.y)) < 4
            }
        }

        elements.append([
            "kind": kind, "label": label, "value": value,
            "identifier": borrowed || identifier == "AdditionalDimmingOverlay" || identifier.hasPrefix("_Tt")
                ? "" : identifier,
            "enabled": node.isEnabled, "selected": node.isSelected,
            "node": number, "within": within, "bar": inBar, "panes": panes,
            "pane": pane.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] } ?? [],
            // Something with a name and nothing in it can be a veil; the region that dismisses a
            // popover lies behind it.
            "leaf": node.children.isEmpty && identifier != "PopoverDismissRegion",
            "secure": node.elementType == .secureTextField,
            "x": Double(centre.x), "y": Double(centre.y),
            "width": Double(frame.width), "height": Double(frame.height),
        ])
    }
}
