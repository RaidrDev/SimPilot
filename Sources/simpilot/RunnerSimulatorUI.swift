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

    func prepare(_ device: SimDevice) async throws {
        let (port, fresh) = try await runners.start(on: device.udid)
        // Starting the runner has already covered the app.
        if !fresh { _ = try RunnerConnection.send(["command": "home"], to: port) }
        // Time for the app to do what it does when a person leaves it, such as saving.
        try await Task.sleep(for: .seconds(1))
    }

    func stop(udid: String) {
        runners.stop(on: udid)
    }

    func screen(of device: SimDevice) async throws -> UIScreen {
        let (port, fresh) = try await runners.start(on: device.udid)
        var cached = await running.apps[device.udid]
        // The app last launched is nearly always the one in front, so it is asked about before
        // asking launchd for the rest. Not after a fresh start: it may have to be brought back.
        if cached == nil, !fresh, let last = lastApp(device.udid) { cached = [last] }
        var apps = if let cached { cached } else { try await runningApps(on: device.udid) }
        // Starting the runner covers whatever was in front.
        if fresh, let last = lastApp(device.udid), apps.contains(last) {
            _ = try RunnerConnection.send(["command": "activate", "app": last], to: port)
        }
        var screen = try read(apps, on: device.udid, port: port)
        // None of the known apps is in front: maybe one that started since.
        if screen.app.isEmpty, cached != nil {
            apps = try await runningApps(on: device.udid)
            if apps != cached { screen = try read(apps, on: device.udid, port: port) }
        }
        await running.set(apps, for: device.udid)
        return screen
    }

    private func read(_ apps: [String], on udid: String, port: UInt16) throws -> RunnerScreen {
        // The app last launched is the likeliest, so it is asked about first.
        let last = lastApp(udid)
        let ordered = apps.filter { $0 == last } + apps.filter { $0 != last }
        return try RunnerScreen(
            answer: RunnerConnection.send(["command": "screen", "apps": ordered], to: port), port: port)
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
        /// Characters to delete before typing over a field.
        var erase = 0
    }

    private struct Item: Decodable {
        var kind: UIElement.Kind
        var label: String
        var value: String?
        var identifier: String?
        var enabled: Bool?
        var selected: Bool?
        var x: Double?, y: Double?, width: Double?, height: Double?
        var erase: Int?
    }

    private struct Answer: Decodable {
        var app: String?
        var elements: [Item]
    }

    /// The bundle the screen belongs to; empty for the system's own screens and alerts.
    let app: String

    let elements: [UIElement]
    let places: [Place]
    var port: UInt16

    init(answer: Data, port: UInt16) throws {
        let decoded = try JSONDecoder().decode(Answer.self, from: answer)
        let items = decoded.elements
        app = decoded.app ?? ""
        elements = items.map {
            UIElement(kind: $0.kind, label: $0.label, value: $0.value ?? "", identifier: $0.identifier ?? "",
                      enabled: $0.enabled ?? true, selected: $0.selected ?? false)
        }
        places = items.map {
            Place(x: $0.x ?? 0, y: $0.y ?? 0, width: $0.width ?? 0, height: $0.height ?? 0, erase: $0.erase ?? 0)
        }
        self.port = port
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

    func press(_ index: Int) throws {
        let point = try touchPoint(index)
        let answer = try RunnerConnection.send(
            ["command": "tap", "x": point.x, "y": point.y, "label": elements[index].label], to: port)
        if (try? JSONSerialization.jsonObject(with: answer) as? [String: Any])?["covered"] as? Bool == true {
            throw UIError(message: "\(elements[index].description) is on screen but something covers it, "
                + "so it was not tapped. `scroll down` (or up) to bring it clear.")
        }
    }

    func setText(_ text: String, at index: Int) throws {
        let place = try place(index)
        _ = try RunnerConnection.send([
            "command": "type", "text": text, "erase": place.erase,
            "x": place.x + max(0, place.width / 2 - 8), "middleX": place.x,
            // A tall text view ends at the bottom; a one-line field is only sure in its middle.
            "y": place.y + (place.height > 60 ? place.height / 2 - 8 : 0),
        ], to: port)
    }

    func submit() throws {
        _ = try RunnerConnection.send(["command": "submit"], to: port)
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
        ], to: port)
    }
}

/// One request to a runner: a JSON line there, a JSON line back.
enum RunnerConnection {
    static func send(_ request: [String: Any], to port: UInt16, seconds: Int = 90) throws -> Data {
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

    /// The port of the simulator's runner, starting it if need be; `fresh` when it just started.
    func start(on udid: String) async throws -> (port: UInt16, fresh: Bool) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let portFile = directory.appendingPathComponent("\(udid).port")
        if let port = alive(portFile) { return (port, false) }

        let lock = try FileLock(directory.appendingPathComponent("\(udid).lock"))
        defer { lock.unlock() }
        if let port = alive(portFile) { return (port, false) }

        let testRun = try build()
        try? FileManager.default.removeItem(at: portFile)
        let log = directory.appendingPathComponent("\(udid).log")
        let process = try Self.detached(
            ["/usr/bin/xcrun", "xcodebuild", "test-without-building", "-xctestrun", testRun.path,
             "-destination", "id=\(udid)"],
            environment: ["TEST_RUNNER_SIMPILOT_PORT_FILE": portFile.path], log: log)
        for _ in 0..<480 {
            if let port = alive(portFile) { return (port, true) }
            var status: Int32 = 0
            if waitpid(process, &status, WNOHANG) == process { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw UIError(message: "The runner did not start in the simulator. See \(log.path)")
    }

    /// Ends the runner of a simulator that is being given back.
    func stop(on udid: String) {
        let portFile = directory.appendingPathComponent("\(udid).port")
        if let port = port(in: portFile) { _ = try? RunnerConnection.send(["command": "quit"], to: port, seconds: 5) }
        // xcodebuild takes minutes to notice on its own, more so once the simulator is deleted.
        let end = Process()
        end.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        end.arguments = ["-KILL", "-f", "test-without-building .*-destination id=\(udid)"]
        if (try? end.run()) != nil { end.waitUntilExit() }
        for kind in ["port", "log", "lock"] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(udid).\(kind)"))
        }
    }

    private func port(in file: URL) -> UInt16? {
        (try? String(contentsOf: file, encoding: .utf8)).flatMap(UInt16.init)
    }

    private func alive(_ file: URL) -> UInt16? {
        guard let port = port(in: file), (try? RunnerConnection.send(["command": "ping"], to: port, seconds: 20)) != nil
        else { return nil }
        return port
    }

    /// The `.xctestrun` of the runner built from these sources by this Xcode.
    private func build() throws -> URL {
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

        // Built from a copy: xcodebuild writes next to the project, and the app is signed.
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("source")
        try FileManager.default.copyItem(at: sources, to: copy)
        let log = folder.appendingPathComponent("build.log")
        var status: Int32 = 0
        let process = try Self.detached(
            ["/usr/bin/xcrun", "xcodebuild", "build-for-testing",
             "-project", copy.appendingPathComponent("SimPilotRunner.xcodeproj").path, "-scheme", "Runner",
             "-destination", "generic/platform=iOS Simulator",
             "-derivedDataPath", folder.appendingPathComponent("dd").path],
            environment: [:], log: log)
        waitpid(process, &status, 0)
        guard status == 0, let found = testRun() else {
            throw UIError(message: "The runner did not build. See \(log.path)")
        }
        FileManager.default.createFile(atPath: done.path, contents: nil)
        removeBuilds(except: folder)
        return found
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
    private static func detached(_ command: [String], environment: [String: String], log: URL) throws -> pid_t {
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&files, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&files, 1, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let variables = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let arguments = command.map { strdup($0) } + [nil]
        let entries = variables.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + entries).forEach { free($0) } }
        var process: pid_t = 0
        let result = posix_spawn(&process, command[0], &files, &attributes, arguments, entries)
        guard result == 0 else { throw UIError(message: "Could not start \(command[1]) (\(result)).") }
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
