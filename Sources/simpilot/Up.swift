import Foundation

/// Runs developer tools (`xcodebuild`, `xcodegen`). Behind a protocol so tests build nothing.
protocol ToolRunning: Sendable {
    /// Runs `tool` in `folder`, sending everything it prints to `log`; returns its exit status.
    func run(_ tool: [String], in folder: URL, log: URL) async throws -> Int32
}

struct ProcessTools: ToolRunning {
    func run(_ tool: [String], in folder: URL, log: URL) async throws -> Int32 {
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = tool
        process.currentDirectoryURL = folder
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }
}

/// An Xcode project or workspace, and how to ask `xcodebuild` about it.
struct XcodeContainer: Equatable {
    let file: URL

    var arguments: [String] {
        [file.pathExtension == "xcworkspace" ? "-workspace" : "-project", file.path]
    }

    var name: String { file.deletingPathExtension().lastPathComponent }

    private static let skipped: Set<String> = ["build", "Pods", "node_modules", "DerivedData", "dd", "Carthage"]

    /// The one in `folder`, or a level below (`ios/`). Workspaces come before projects.
    static func find(in folder: URL, depth: Int = 1) throws -> XcodeContainer? {
        func contents(_ folder: URL) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") }
        }
        let top = contents(folder)
        let below = top.filter { !skipped.contains($0.lastPathComponent) && !$0.pathExtension.hasPrefix("xc") }
            .flatMap(contents)
        for level in [top, below].prefix(depth + 1) {
            for kind in ["xcworkspace", "xcodeproj"] {
                let found = level.filter { $0.pathExtension == kind }
                if found.count == 1 { return XcodeContainer(file: found[0]) }
                if found.count > 1 {
                    let names = found.map(\.lastPathComponent).sorted().joined(separator: ", ")
                    throw UIError(message: "Several projects here (\(names)): pick one with --project or --workspace.")
                }
            }
        }
        return nil
    }
}

enum BuildOutput {
    /// The JSON in what `xcodebuild` printed, which comes wrapped in log lines. Its own brackets
    /// stand alone on a line; those in the noise don't.
    static func json(in output: Data) -> Any? {
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.firstIndex(where: { $0 == "[" || $0 == "{" || $0.hasPrefix("[{") || $0.hasPrefix("{\"") })
        else { return nil }
        let closing = lines[first].hasPrefix("[") ? "]" : "}"
        let last = lines[first...].lastIndex { $0.hasSuffix(closing) } ?? first
        return try? JSONSerialization.jsonObject(with: Data(lines[first...last].joined(separator: "\n").utf8))
    }

    /// What went wrong, without the thousands of lines around it.
    static func errors(in log: String) -> [String] {
        var seen: Set<String> = []
        return log.split(separator: "\n").map(String.init).filter {
            ($0.contains(": error:") || $0.hasPrefix("error:") || $0.contains(": fatal error:")
                || $0.hasPrefix("xcodebuild: error:")) && seen.insert($0).inserted
        }
    }

    /// The app a scheme produces, from `-showBuildSettings -json`.
    static func product(from settings: Data) -> (path: URL, bundle: String)? {
        guard let targets = json(in: settings) as? [[String: Any]] else { return nil }
        return targets.lazy.compactMap { $0["buildSettings"] as? [String: String] }.compactMap { settings in
            guard settings["PRODUCT_TYPE"] == "com.apple.product-type.application",
                  let folder = settings["TARGET_BUILD_DIR"], let name = settings["WRAPPER_NAME"],
                  let bundle = settings["PRODUCT_BUNDLE_IDENTIFIER"]
            else { return nil }
            return (URL(fileURLWithPath: folder).appendingPathComponent(name), bundle)
        }.first
    }
}

extension AgentCLI {
    /// From a project folder to its app on screen, on the caller's own simulator.
    func up(_ arguments: CLIArguments) async throws -> Any {
        let logs = FileManager.default.temporaryDirectory.appendingPathComponent("simpilot-up-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let container = try await container(arguments, logs: logs)
        let scheme = try await scheme(of: container, arguments["scheme"], logs: logs)
        let (claim, device) = try await claimed(arguments)
        if arguments.flag("fresh"), !claim.temporary, !arguments.flag("force") {
            throw UsageError(message: "--fresh erases the app's data, and \(device.name) is not a temporary "
                + "simulator. Add --force if that is what you want.")
        }

        let xcodebuild = ["xcrun", "xcodebuild"] + container.arguments
            + ["-scheme", scheme, "-destination", "id=\(device.udid)"]
        let log = logs.appendingPathComponent("build.log")
        let started = claims.now()
        guard try await tools.run(xcodebuild + ["build"], in: directory, log: log) == 0 else {
            let errors = BuildOutput.errors(in: (try? String(contentsOf: log, encoding: .utf8)) ?? "")
            let shown = errors.prefix(20).joined(separator: "\n")
            throw PlainError(message: "The build failed:\n\(errors.isEmpty ? "(no error lines)" : shown)"
                + (errors.count > 20 ? "\n… \(errors.count - 20) more" : "") + "\nFull log: \(log.path)")
        }
        let seconds = Int(claims.now().timeIntervalSince(started).rounded())

        let settings = logs.appendingPathComponent("settings.json")
        _ = try await tools.run(xcodebuild + ["-showBuildSettings", "-json"], in: directory, log: settings)
        guard let product = BuildOutput.product(from: (try? Data(contentsOf: settings)) ?? Data()) else {
            throw UIError(message: "The scheme “\(scheme)” builds no app. Pick another with --scheme.")
        }

        let service = claims.service
        if device.isBooted { try await ui?.leaveApp(product.bundle, on: device) }
        await service.terminate(product.bundle, on: device.udid)
        if arguments.flag("fresh") { try? await service.uninstall(product.bundle, on: device.udid) }
        try await service.install(product.path, on: device.udid)
        try await service.launch(product.bundle, on: device.udid)
        let screen = try await opened(product.bundle, on: device, step: ["launch", "--bundle", product.bundle]
            + (arguments.flag("fresh") ? ["--fresh"] : []))
        return "built \(scheme) in \(seconds) s\n\(screen)"
    }

    private func container(_ arguments: CLIArguments, logs: URL) async throws -> XcodeContainer {
        if let given = arguments["workspace"] ?? arguments["project"] {
            return XcodeContainer(file: URL(fileURLWithPath: given, relativeTo: directory).absoluteURL)
        }
        let spec = directory.appendingPathComponent("project.yml")
        let described = FileManager.default.fileExists(atPath: spec.path)
        // A spec here says what this folder builds: a project further down is something else.
        if let found = try XcodeContainer.find(in: directory, depth: described ? 0 : 1) { return found }
        // Projects described by XcodeGen are often not committed. Theirs is generated out of the
        // way, so the repository stays as it was found.
        if described {
            let name = directory.standardizedFileURL.path.replacingOccurrences(of: "/", with: "-")
            let generated = URL.cachesDirectory.appendingPathComponent("SimPilot/projects/\(name)")
            try FileManager.default.createDirectory(at: generated, withIntermediateDirectories: true)
            let log = logs.appendingPathComponent("xcodegen.log")
            let command = ["xcodegen", "generate", "--quiet", "--spec", spec.path,
                           "--project", generated.path, "--project-root", directory.path]
            guard try await tools.run(command, in: directory, log: log) == 0 else {
                throw UIError(message: "`xcodegen generate` failed on project.yml. If it is not what builds "
                    + "this folder's app, pass --project or --workspace. See \(log.path)")
            }
            if let found = try XcodeContainer.find(in: generated) { return found }
        }
        throw UsageError(message: "No Xcode project here. Run `up` in the project's folder, or pass --project.")
    }

    private func scheme(of container: XcodeContainer, _ given: String?, logs: URL) async throws -> String {
        if let given { return given }
        let log = logs.appendingPathComponent("list.json")
        _ = try await tools.run(["xcrun", "xcodebuild"] + container.arguments + ["-list", "-json"],
                                in: directory, log: log)
        let json = BuildOutput.json(in: (try? Data(contentsOf: log)) ?? Data()) as? [String: Any]
        let info = (json?["project"] ?? json?["workspace"]) as? [String: Any]
        let schemes = info?["schemes"] as? [String] ?? []
        if schemes.count == 1 { return schemes[0] }
        if schemes.contains(container.name) { return container.name }
        throw UsageError(message: schemes.isEmpty
            ? "\(container.file.lastPathComponent) has no schemes."
            : "Pick a scheme with --scheme: \(schemes.joined(separator: ", ")).")
    }
}

/// An error printed as it is, lines and all.
struct PlainError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
