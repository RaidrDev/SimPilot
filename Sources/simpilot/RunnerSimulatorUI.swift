import CryptoKit
import Foundation

/// Reads and drives a simulator through the runner inside it (see `Runner/`). It needs no
/// window, no Mac permission and no pointer, so agents work while the Mac is used or locked.
struct RunnerSimulatorUI: SimulatorUI {
    let runners: RunnerStore
    let simctl: SimctlExecuting
    /// The app last launched on a simulator, to bring back after the runner takes its place.
    var lastApp: @Sendable (String) -> String?
    /// Asking launchd takes far longer than reading the screen, so the answer is kept.
    private let running = RunningApps()

    func prepare(_ device: SimDevice, closing: String?) async throws {
        let (runner, _) = try await runners.start(on: device.udid)
        // Some of the system's own processes always say they are in front, and hold nothing of ours.
        let last = lastApp(device.udid)
        let running = try await runningApps(on: device.udid)
        let apps = Self.toLeave(running: running, closing: closing, last: last)
        let answer = try RunnerConnection.send(["command": "leave", "apps": apps], to: runner)
        guard (try? JSONSerialization.jsonObject(with: answer) as? [String: Any])?["left"] as? Bool == true else {
            throw StillInFront()
        }
        // Time for the app to do what it does when a person leaves it, such as saving.
        try await Task.sleep(for: .seconds(1))
    }

    /// The apps to send to the background: the one about to be closed and the one last in use.
    /// When neither is known, every one that is not the system's.
    static func toLeave(running: [String], closing: String?, last: String?) -> [String] {
        var known: [String] = []
        for app in [closing, last].compactMap({ $0 }) where running.contains(app) && !known.contains(app) {
            known.append(app)
        }
        if !known.isEmpty || closing != nil { return known }
        return running.filter { !$0.hasPrefix("com.apple.") }
    }

    func stop(udid: String) {
        runners.stop(on: udid)
    }

    func screen(of device: SimDevice) async throws -> UIScreen {
        let (runner, fresh) = try await runners.start(on: device.udid)
        var cached = await running.apps[device.udid]
        // The app last launched is nearly always the one in front, so it is asked about before
        // asking launchd for the rest. Not after a fresh start: it may have to be brought back.
        if cached == nil, !fresh, let last = lastApp(device.udid) { cached = [last] }
        var apps = if let cached { cached } else { try await runningApps(on: device.udid) }
        // Starting the runner covers whatever was in front.
        if fresh, let last = lastApp(device.udid), apps.contains(last) {
            _ = try RunnerConnection.send(["command": "activate", "app": last], to: runner)
        }
        var screen = try read(apps, on: device.udid, runner: runner)
        // None of the known apps is in front: maybe one that started since.
        if screen.app.isEmpty, cached != nil {
            apps = try await runningApps(on: device.udid)
            if apps != cached { screen = try read(apps, on: device.udid, runner: runner) }
        }
        await running.set(apps, for: device.udid)
        return screen
    }

    private func read(_ apps: [String], on udid: String, runner: RunnerEndpoint) throws -> RunnerScreen {
        // The app last launched is the likeliest, so it is asked about first.
        let last = lastApp(udid)
        let ordered = apps.filter { $0 == last } + apps.filter { $0 != last }
        return try RunnerScreen(
            answer: RunnerConnection.send(["command": "screen", "apps": ordered], to: runner), runner: runner)
    }

    /// The apps that could be in front, as launchd names them.
    private func runningApps(on udid: String) async throws -> [String] {
        let list = try await simctl.run(["spawn", udid, "launchctl", "list"])
        return String(decoding: list, as: UTF8.self).split(separator: "\n").compactMap { line in
            guard line.first?.isNumber == true, let start = line.range(of: "UIKitApplication:"),
                  let end = line[start.upperBound...].firstIndex(of: "[")
            else { return nil }
            let bundle = String(line[start.upperBound..<end])
            return bundle.hasPrefix(RunnerStore.bundlePrefix) || bundle == "com.apple.springboard" ? nil : bundle
        }
    }
}

private actor RunningApps {
    var apps: [String: [String]] = [:]

    func set(_ list: [String], for udid: String) {
        apps[udid] = list
    }
}

struct RunnerScreen: UIScreen {
    /// Where an element is, in the simulator's points.
    struct Place: Decodable, Sendable {
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        /// The element's number in the runner's reading, and the controls it is part of.
        var node = 0
        var within: [Int] = []
        /// In a navigation bar, tab bar or toolbar.
        var bar = false
        /// The scrolling containers it is in, and the frame (x, y, width, height) of the innermost.
        var panes: [Int] = []
        var pane: [Double] = []
        /// Holds nothing: with a name, it can be a veil.
        var leaf = false

        func holds(_ x: Double, _ y: Double) -> Bool {
            abs(x - self.x) <= width / 2 && abs(y - self.y) <= height / 2
        }

        func isCentred(on other: Place) -> Bool {
            abs(x - other.x) <= 1 && abs(y - other.y) <= 1
        }

        /// Whether this one's pane lies inside the other's and is another one: a sheet or a panel
        /// over the page behind it.
        func floats(over other: Place) -> Bool {
            guard pane.count == 4, other.pane.count == 4, let mine = panes.last, let theirs = other.panes.last,
                  !panes.contains(theirs), !other.panes.contains(mine), pane != other.pane
            else { return false }
            return pane[0] >= other.pane[0] && pane[1] >= other.pane[1]
                && pane[0] + pane[2] <= other.pane[0] + other.pane[2]
                && pane[1] + pane[3] <= other.pane[1] + other.pane[3]
        }

        func holds(_ other: Place) -> Bool {
            holds(other.x - other.width / 2, other.y - other.height / 2)
                && holds(other.x + other.width / 2, other.y + other.height / 2)
        }
    }

    private struct Item: Decodable {
        var kind: UIElement.Kind
        var label: String
        var value: String?
        var identifier: String?
        var enabled: Bool?
        var selected: Bool?
        var secure: Bool?
        var x: Double?, y: Double?, width: Double?, height: Double?
        var node: Int?
        var within: [Int]?
        var bar: Bool?
        var panes: [Int]?
        var pane: [Double]?
        var leaf: Bool?
    }

    private struct Answer: Decodable {
        var app: String?
        var elements: [Item]
        var screen: [Double]?
    }

    /// The bundle the screen belongs to; empty for the system's own screens and alerts.
    let app: String

    let elements: [UIElement]
    let places: [Place]
    /// Width and height of what was read; empty when the runner doesn't say.
    let size: [Double]
    let runner: RunnerEndpoint

    init(answer: Data, runner: RunnerEndpoint) throws {
        let decoded = try JSONDecoder().decode(Answer.self, from: answer)
        let items = decoded.elements
        app = decoded.app ?? ""
        elements = items.map {
            UIElement(kind: $0.kind, label: $0.label, value: $0.value ?? "", identifier: $0.identifier ?? "",
                      enabled: $0.enabled ?? true, selected: $0.selected ?? false, secure: $0.secure)
        }
        places = items.map {
            Place(x: $0.x ?? 0, y: $0.y ?? 0, width: $0.width ?? 0, height: $0.height ?? 0,
                  node: $0.node ?? 0, within: $0.within ?? [], bar: $0.bar ?? false,
                  panes: $0.panes ?? [], pane: $0.pane ?? [], leaf: $0.leaf ?? false)
        }
        size = decoded.screen ?? []
        self.runner = runner
    }

    /// A summary line such as “keyboard shown” has nowhere to be touched.
    private func place(_ index: Int) throws -> Place {
        guard places[index].width > 0 else { throw UIError(message: "\(elements[index].description) can't be touched.") }
        return places[index]
    }

    /// Where a tap on the element lands.
    func touchPoint(_ index: Int) throws -> (x: Double, y: Double) {
        let place = try place(index)
        // A switch in a list is as wide as its row, and only the control at the end flips it.
        let x = elements[index].kind == .toggle ? place.x + max(0, place.width / 2 - 30) : place.x
        return (x, place.y)
    }

    /// Another element on the spot where this one would be touched. XCTest lists elements in
    /// reading order, not in the order they are drawn, so which one is on top can't be told: only
    /// the layouts where it is known are ruled out.
    func sharing(_ index: Int, at point: (x: Double, y: Double)) -> UIElement? {
        elements.indices.first { other in
            other != index && places[other].width > 0 && places[other].holds(point.x, point.y)
                && canCover(other, index)
        }.map { elements[$0] }
    }

    private func canCover(_ other: Int, _ index: Int) -> Bool {
        let mine = places[index], theirs = places[other]
        switch elements[other].kind {
        case .heading: return false
        case .other: if !theirs.leaf { return false }
        // A backdrop.
        case .image: if theirs.holds(mine) { return false }
        // A label drawn right on the middle of it, not big enough to be a veil over it.
        case .text: if theirs.isCentred(on: mine), !theirs.holds(mine) { return false }
        // A button inside a field, such as the one that clears it, is drawn on the field.
        case .field: if [.button, .toggle].contains(elements[index].kind), theirs.holds(mine) { return false }
        default: break
        }
        // One is part of the other.
        if theirs.node != 0 && mine.within.contains(theirs.node)
            || mine.node != 0 && theirs.within.contains(mine.node) { return false }
        // Bars are drawn over what scrolls, and so is what floats over a list or a page. Only a list
        // that fills the screen is taken for the page: a smaller one may be a panel or a dropdown
        // lying on top.
        if mine.bar && !theirs.bar || mine.panes.isEmpty && fillsScreen(theirs.pane) { return false }
        return !mine.floats(over: theirs)
    }

    private func fillsScreen(_ pane: [Double]) -> Bool {
        pane.count == 4 && size.count == 2 && pane[2] >= size[0] * 0.9 && pane[3] >= size[1] * 0.9
    }

    private func refuseShared(_ index: Int, at point: (x: Double, y: Double), _ outcome: String) throws {
        guard let other = sharing(index, at: point) else { return }
        throw UIError(message: "\(other.description) shares the spot where \(elements[index].description) "
            + "would be touched, and XCTest can't tell which is on top, \(outcome). `screenshot` shows it; "
            + "if the one you want is on top, add --anyway.")
    }

    func press(_ index: Int, anyway: Bool) throws {
        let point = try touchPoint(index)
        if !anyway { try refuseShared(index, at: point, "so it was not tapped") }
        let answer = try RunnerConnection.send(
            ["command": "tap", "x": point.x, "y": point.y, "label": elements[index].label], to: runner)
        try refuseCovered(answer, index, "so it was not tapped")
    }

    private func refuseCovered(_ answer: Data, _ index: Int, _ outcome: String) throws {
        if (try? JSONSerialization.jsonObject(with: answer) as? [String: Any])?["covered"] as? Bool == true {
            throw UIError(message: "\(elements[index].description) is on screen but something covers it, "
                + "\(outcome). `scroll down` (or up) to bring it clear.")
        }
    }

    func setText(_ text: String, at index: Int, anyway: Bool, rewrites: Bool) throws -> String? {
        let place = try place(index)
        // A tall text view takes the tap anywhere; a one-line field is only sure in its middle.
        if !anyway { try refuseShared(index, at: (place.x, place.y), "so nothing was typed") }
        let answer = try RunnerConnection.send([
            "command": "type", "text": text, "rewrites": rewrites,
            "x": place.x, "y": place.y, "endX": place.x + max(0, place.width / 2 - 8),
        ], to: runner)
        try refuseCovered(answer, index, "so nothing was typed")
        if (try? JSONSerialization.jsonObject(with: answer) as? [String: Any])?["vanished"] as? Bool == true {
            throw UIError(message: "\(elements[index].description) disappeared while it was being emptied, so "
                + "nothing was typed. `look` shows what is there now.")
        }
        guard let held = Self.mistyped(answer, text) else { return nil }
        let message = "the field holds “\(held)”, not what was typed"
        guard rewrites else {
            throw UIError(message: message + ". If the field rewrites what is typed, add --allow-rewrite.")
        }
        return "warning: " + message
    }

    /// What the field holds when it is not what was typed. A password field doesn't say.
    static func mistyped(_ answer: Data, _ text: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
              var held = object["value"] as? String
        else { return nil }
        // An empty field shows its placeholder as its value.
        if held == object["placeholder"] as? String, held != text { held = "" }
        // A final line break only ends the editing of a one-line field.
        return held == text || text.hasSuffix("\n") && held == text.dropLast() ? nil : held
    }

    func submit() throws {
        _ = try RunnerConnection.send(["command": "submit"], to: runner)
    }

    func submitTyped() throws -> Bool {
        let answer = try RunnerConnection.send(["command": "submitTyped"], to: runner)
        return (try? JSONSerialization.jsonObject(with: answer) as? [String: Any])?["pressed"] as? Bool == true
    }

    /// Drags across the element, or the middle of the screen: towards `direction`'s content.
    func scroll(_ direction: ScrollDirection, at index: Int?) throws {
        let area: Place
        if let index {
            area = try place(index)
        } else {
            let right = places.map { $0.x + $0.width / 2 }.max() ?? 400
            let bottom = places.map { $0.y + $0.height / 2 }.max() ?? 800
            area = Place(x: right / 2, y: bottom / 2, width: right, height: bottom)
        }
        let (dx, dy): (Double, Double) = switch direction {
        case .down: (0, -area.height * 0.3)
        case .up: (0, area.height * 0.3)
        case .right: (-area.width * 0.35, 0)
        case .left: (area.width * 0.35, 0)
        }
        _ = try RunnerConnection.send([
            "command": "drag", "x": area.x - dx, "y": area.y - dy, "toX": area.x + dx, "toY": area.y + dy,
        ], to: runner)
    }
}

/// Where a simulator's runner listens, and the secret it was started with.
struct RunnerEndpoint: Equatable, Sendable {
    let port: UInt16
    let token: String

    /// A runner left running by another version would misread what is asked of it.
    static let version = 5

    /// What only the runner holding `token` in the simulator `udid` can answer to `nonce`.
    static func proof(token: String, nonce: String, udid: String) -> String {
        let key = SymmetricKey(data: Data(token.utf8))
        return HMAC<SHA256>.authenticationCode(for: Data("\(nonce)|\(udid)".utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Asks whoever listens to show it is that runner, without telling it the secret.
    func isRunner(of udid: String, seconds: Int = 20) -> Bool {
        let nonce = UUID().uuidString
        guard let data = try? RunnerConnection.send(["command": "ping", "nonce": nonce], port: port, seconds: seconds),
              let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return false }
        return answer["udid"] as? String == udid && answer["version"] as? Int == Self.version
            && answer["proof"] as? String == Self.proof(token: token, nonce: nonce, udid: udid)
    }
}

/// One request to a runner: a JSON line there, a JSON line back.
enum RunnerConnection {
    static func send(_ request: [String: Any], to runner: RunnerEndpoint, seconds: Int = 90) throws -> Data {
        try send(request.merging(["token": runner.token]) { $1 }, port: runner.port, seconds: seconds)
    }

    static func send(_ request: [String: Any], port: UInt16, seconds: Int) throws -> Data {
        let gone = UIError(message: "The simulator's runner stopped answering. Run the command again.")
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw gone }
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw gone }
        var line = try JSONSerialization.data(withJSONObject: request)
        line.append(0x0A)
        let sent = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        guard sent == line.count else { throw gone }
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while answer.last != 0x0A {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { throw gone }
            answer.append(contentsOf: buffer.prefix(count))
        }
        if let object = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
           let message = object["error"] as? String {
            throw UIError(message: message)
        }
        return answer
    }
}

/// Builds the runner once per Xcode, and keeps one running in each simulator that is driven.
struct RunnerStore: Sendable {
    static let bundlePrefix = "dev.raidr.simpilot.runner"

    /// The runner's project, as installed with the command.
    let sources: URL?
    /// Where it is built, and what is running.
    let directory: URL

    /// How long the runner may take to build, and then to start.
    private static let buildSeconds = 600, startSeconds = 120

    private func file(_ udid: String, _ kind: String) -> URL { directory.appendingPathComponent("\(udid).\(kind)") }

    /// The simulator's runner, starting it if need be; `fresh` when it just started.
    func start(on udid: String) async throws -> (runner: RunnerEndpoint, fresh: Bool) {
        // Its token, and what XCTest keeps of a run, are nobody else's business.
        try PrivateFiles.folder(directory)
        if let runner = running(on: udid) { return (runner, false) }

        let lock = try FileLock(file(udid, "lock"))
        defer { lock.unlock() }
        if let runner = running(on: udid) { return (runner, false) }

        retireUnauthenticated(udid)
        // One that stopped answering, or that a cancelled command left starting.
        ProcessRecord.kill(recordedIn: file(udid, "pid"))
        let testRun = try await build()
        let portFile = file(udid, "port")
        try? FileManager.default.removeItem(at: portFile)
        let token = UUID().uuidString + UUID().uuidString
        try PrivateFiles.write(Data(token.utf8), to: file(udid, "token"))
        let log = file(udid, "log")
        for kind in ["log", "dd", "xcresult"] { try? FileManager.default.removeItem(at: file(udid, kind)) }
        let process = try Self.detached(
            Self.command(testRun: testRun, udid: udid, port: portFile,
                         derived: file(udid, "dd"), results: file(udid, "xcresult")),
            environment: ["TEST_RUNNER_SIMPILOT_PORT_FILE": portFile.path, "TEST_RUNNER_SIMPILOT_TOKEN": token],
            log: log)
        ProcessRecord.save(process, to: file(udid, "pid"))
        let interrupt = KillOnInterrupt(process)
        defer { interrupt.cancel() }
        var started = false
        defer { if !started { killpg(process, SIGKILL) } }
        for _ in 0..<(Self.startSeconds * 4) {
            if let runner = running(on: udid) {
                started = true
                return (runner, true)
            }
            var status: Int32 = 0
            if waitpid(process, &status, WNOHANG) == process { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw UIError(message: "The runner did not start in the simulator. See \(log.path)")
    }

    /// XCTest writes down what it types, passwords included: in its results and in its output.
    /// Both go to the private folder, the output only until the runner answers, and the results
    /// are deleted with it.
    static func command(testRun: URL, udid: String, port: URL, derived: URL, results: URL) -> [String] {
        quietAfterStart(
            ["/usr/bin/xcrun", "xcodebuild", "test-without-building", "-xctestrun", testRun.path,
             "-destination", "id=\(udid)", "-derivedDataPath", derived.path, "-resultBundlePath", results.path,
             "-collect-test-diagnostics", "never"],
            port: port, leftovers: [derived, results])
    }

    /// `command`, printing nothing once it has written its port, and leaving no `leftovers`.
    static func quietAfterStart(_ command: [String], port: URL, leftovers: [URL]) -> [String] {
        let script = #"""
        port=$1 derived=$2 results=$3
        shift 3
        "$@" 2>&1 | { quiet=; while IFS= read -r line; do
            [ -n "$quiet" ] && continue
            if [ -e "$port" ]; then quiet=1; continue; fi
            printf '%s\n' "$line"
        done; }
        rm -rf "$derived" "$results"
        """#
        return ["/bin/sh", "-c", script, "runner", port.path] + leftovers.map(\.path) + command
    }

    /// Ends the runner of a simulator that is being given back.
    func stop(on udid: String) {
        if let runner = running(on: udid, seconds: 5) {
            _ = try? RunnerConnection.send(["command": "quit"], to: runner, seconds: 5)
        }
        retireUnauthenticated(udid)
        // xcodebuild takes minutes to notice on its own, more so once the simulator is deleted.
        // Only the one started here: others may be testing on the same simulator.
        ProcessRecord.kill(recordedIn: file(udid, "pid"))
        for kind in ["port", "token", "pid", "log", "lock", "dd", "xcresult"] {
            try? FileManager.default.removeItem(at: file(udid, kind))
        }
    }

    /// A runner left by a version without secrets has no record to end it by, but still obeys
    /// being asked to quit.
    func retireUnauthenticated(_ udid: String) {
        guard !FileManager.default.fileExists(atPath: file(udid, "token").path),
              let port = (try? String(contentsOf: file(udid, "port"), encoding: .utf8)).flatMap(UInt16.init)
        else { return }
        _ = try? RunnerConnection.send(["command": "quit"], port: port, seconds: 5)
        try? FileManager.default.removeItem(at: file(udid, "port"))
    }

    /// The runner that answers for this simulator: not whatever took over its old port.
    func running(on udid: String, seconds: Int = 20) -> RunnerEndpoint? {
        func read(_ kind: String) -> String? { try? String(contentsOf: file(udid, kind), encoding: .utf8) }
        guard let port = read("port").flatMap(UInt16.init), let token = read("token") else { return nil }
        let runner = RunnerEndpoint(port: port, token: token)
        return runner.isRunner(of: udid, seconds: seconds) ? runner : nil
    }

    /// The `.xctestrun` of the runner built from these sources by this Xcode.
    private func build() async throws -> URL {
        guard let sources, FileManager.default.fileExists(atPath: sources.path) else {
            throw UIError(message: "The runner's sources are missing: reinstall with install.sh.")
        }
        let lock = try FileLock(directory.appendingPathComponent("build.lock"))
        defer { lock.unlock() }
        let folder = directory.appendingPathComponent("build-\(try fingerprint(of: sources))")
        let products = folder.appendingPathComponent("dd/Build/Products")
        func testRun() -> URL? {
            (try? FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil))?
                .first { $0.pathExtension == "xctestrun" }
        }
        let done = folder.appendingPathComponent("done")
        if FileManager.default.fileExists(atPath: done.path), let found = testRun() { return found }

        // A command that was killed leaves its build running: it must not write under this one.
        let record = directory.appendingPathComponent("build.pid")
        ProcessRecord.kill(recordedIn: record)
        // Built from a copy: xcodebuild writes next to the project, and the app is signed.
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("source")
        try FileManager.default.copyItem(at: sources, to: copy)
        let log = folder.appendingPathComponent("build.log")
        let process = try Self.detached(
            ["/usr/bin/xcrun", "xcodebuild", "build-for-testing",
             "-project", copy.appendingPathComponent("SimPilotRunner.xcodeproj").path, "-scheme", "Runner",
             "-destination", "generic/platform=iOS Simulator",
             "-derivedDataPath", folder.appendingPathComponent("dd").path],
            environment: [:], log: log)
        ProcessRecord.save(process, to: record)
        let interrupt = KillOnInterrupt(process)
        defer { interrupt.cancel() }
        let status = try await Self.wait(for: process, seconds: Self.buildSeconds)
        try? FileManager.default.removeItem(at: record)
        guard status == 0, let found = testRun() else {
            throw UIError(message: "The runner did not build. See \(log.path)")
        }
        FileManager.default.createFile(atPath: done.path, contents: nil)
        removeBuilds(except: folder)
        return found
    }

    /// The exit status, killing the process and its children when it takes too long.
    static func wait(for process: pid_t, seconds: Int) async throws -> Int32 {
        var status: Int32 = 0
        let deadline = ContinuousClock.now + .seconds(seconds)
        do {
            while waitpid(process, &status, WNOHANG) == 0 {
                if ContinuousClock.now >= deadline {
                    throw UIError(message: "Building the runner took more than \(seconds) s.")
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            killpg(process, SIGKILL)
            waitpid(process, &status, 0)
            throw error
        }
        return status
    }

    /// Builds of older sources or Xcodes take space and are never used again.
    private func removeBuilds(except current: URL) {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in folders where name.hasPrefix("build-") && name != current.lastPathComponent {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private func fingerprint(of sources: URL) throws -> String {
        var hash = SHA256()
        for path in try FileManager.default.subpathsOfDirectory(atPath: sources.path).sorted() {
            if let data = FileManager.default.contents(atPath: sources.appendingPathComponent(path).path) {
                hash.update(data: Data(path.utf8))
                hash.update(data: data)
            }
        }
        let version = Process()
        let pipe = Pipe()
        version.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        version.arguments = ["xcodebuild", "-version"]
        version.standardOutput = pipe
        try version.run()
        hash.update(data: pipe.fileHandleForReading.readDataToEndOfFile())
        version.waitUntilExit()
        return hash.finalize().prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// Starts a process that outlives this command: its own session, and none of our pipes,
    /// so whoever waits for `simpilot` to finish doesn't wait for the runner too.
    static func detached(_ command: [String], environment: [String: String], log: URL) throws -> pid_t {
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&files, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&files, 1, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        // Without what this process ignores or blocks, so it can still be interrupted.
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)

        let variables = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let arguments = command.map { strdup($0) } + [nil]
        let entries = variables.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + entries).forEach { free($0) } }
        var process: pid_t = 0
        let result = posix_spawn(&process, command[0], &files, &attributes, arguments, entries)
        guard result == 0 else { throw UIError(message: "Could not start \(command[0]) (\(result)).") }
        return process
    }
}

private struct FileLock {
    private let descriptor: Int32

    init(_ file: URL) throws {
        descriptor = open(file.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0, flock(descriptor, LOCK_EX) == 0 else {
            throw UIError(message: "Could not lock \(file.path).")
        }
    }

    func unlock() {
        close(descriptor)
    }
}

/// A process this command started, remembered so that it, and only it, can be ended later.
enum ProcessRecord {
    /// When the process started: a number alone may by now belong to another one.
    private static func start(of process: pid_t) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let time = info.kp_proc.p_un.__p_starttime
        return "\(time.tv_sec).\(time.tv_usec)"
    }

    static func save(_ process: pid_t, to file: URL) {
        guard let start = start(of: process) else { return }
        try? PrivateFiles.write(Data("\(process) \(start)".utf8), to: file)
    }

    /// Kills the recorded process and its children, if it is still the same one.
    static func kill(recordedIn file: URL) {
        let parts = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: " ") ?? []
        guard parts.count == 2, let process = pid_t(parts[0]), process > 1,
              start(of: process) == String(parts[1])
        else { return }
        // Each was started as the leader of its own group.
        killpg(process, SIGKILL)
        try? FileManager.default.removeItem(at: file)
    }
}

/// Takes a detached process down when the command waiting for it is interrupted.
private struct KillOnInterrupt {
    private static let signals = [SIGINT, SIGTERM, SIGHUP]
    private let sources: [DispatchSourceSignal]

    init(_ group: pid_t) {
        sources = Self.signals.map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler {
                killpg(group, SIGKILL)
                _exit(128 + number)
            }
            source.resume()
            return source
        }
    }

    func cancel() {
        sources.forEach { $0.cancel() }
        Self.signals.forEach { signal($0, SIG_DFL) }
    }
}
