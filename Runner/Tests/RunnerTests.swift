import CryptoKit
import XCTest

/// One long test that answers `simpilot`: one JSON line in, one JSON line out, per connection.
final class RunnerTests: XCTestCase {
    /// Gives the simulator back when nobody has asked for anything in a while.
    private static let idleMinutes: Int32 = 30

    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    /// What the last screen came from: points are relative to it.
    private var front: XCUIApplication?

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
        return ["udid": udid, "proof": proof.map { String(format: "%02x", $0) }.joined()]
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
            let ends = [CGPoint(x: number("x"), y: number("y")), CGPoint(x: number("middleX"), y: number("y"))]
            // Tapping a covered field would press whatever lies on it.
            if isFieldCovered(at: ends[1]) { return ["covered": true] }
            // Held on to as itself: the form may move when the keyboard comes up.
            let field = fields().first { $0.frame.contains(ends[1]) }
            // Tapping near the far end leaves the cursor after the last character. Some fields
            // only take focus where their text is, so the middle is tried next.
            point(number("x"), number("y")).tap()
            if !keyboard(within: 1) { point(number("middleX"), number("y")).tap() }
            let erase = String(repeating: XCUIKeyboardKey.delete.rawValue, count: Int(number("erase")))
            let text = erase + (request["text"] as? String ?? "")
            guard let app = front, keyboard(within: 3) else {
                return ["error": "No keyboard came up: is that a text field?"]
            }
            // The keyboard may still belong to the field typed in before.
            if !hasFocus(field, tappedAt: ends) {
                return ["error": "That field did not take the focus, so nothing was typed."]
            }
            app.typeText(text)
        case "submit":
            guard let app = front, app.keyboards.firstMatch.exists else { return ["error": "No keyboard is showing."] }
            app.typeText("\n")
        case "drag":
            point(number("x"), number("y"))
                .press(forDuration: 0.05, thenDragTo: point(number("toX"), number("toY")))
        case "home":
            XCUIDevice.shared.press(.home)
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
        return ["app": app, "elements": reader.elements]
    }
}

/// Turns the accessibility tree into the short list a person would name.
private struct Reader {
    let screen: CGRect
    var elements: [[String: Any]] = []
    private var keyboardTop = CGFloat.infinity

    init(screen: CGRect) {
        self.screen = screen
    }

    mutating func read(_ root: any XCUIElementSnapshot) {
        keyboardTop = Self.keyboard(in: root)?.frame.minY ?? .infinity
        walk(root, inControl: false)
        if keyboardTop != .infinity {
            elements.append(["kind": "other", "label": "keyboard shown"])
        }
    }

    private static func keyboard(in node: any XCUIElementSnapshot) -> (any XCUIElementSnapshot)? {
        if node.elementType == .keyboard { return node }
        return node.children.lazy.compactMap(keyboard).first
    }

    private mutating func walk(_ node: any XCUIElementSnapshot, inControl: Bool) {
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
        add(node, kind: kind, control: control, inControl: inControl)
        for child in node.children {
            walk(child, inControl: inControl || control)
        }
    }

    private mutating func add(_ node: any XCUIElementSnapshot, kind: String, control: Bool, inControl: Bool) {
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
        var erase = 0
        if kind == "field" {
            // A field is known by its placeholder, which an empty one also reports as its value.
            let placeholder = node.placeholderValue ?? ""
            if value == placeholder { value = "" }
            erase = value.count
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
            "enabled": node.isEnabled, "selected": node.isSelected, "erase": erase,
            "secure": node.elementType == .secureTextField,
            "x": Double(centre.x), "y": Double(centre.y),
            "width": Double(frame.width), "height": Double(frame.height),
        ])
    }
}
