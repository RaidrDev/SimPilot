import Foundation

struct ProcessSimctlExecutor: SimctlExecuting {
    var executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    var leadingArguments = ["simctl"]

    func run(_ arguments: [String], input: Data?) async throws -> Data {
        let executableURL = executableURL
        let allArguments = leadingArguments + arguments
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try Self.execute(executableURL, allArguments, input: input, reportedArguments: arguments)
                })
            }
        }
    }

    private static func execute(
        _ executableURL: URL, _ arguments: [String], input: Data?, reportedArguments: [String]
    ) throws -> Data {
        // stderr and stdin go through files: with three pipes, a chatty command can fill one
        // that nobody is draining yet and hang forever.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("SimPilot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let errorURL = scratch.appendingPathComponent("stderr")
        let inputURL = scratch.appendingPathComponent("stdin")
        try Data().write(to: errorURL)
        try (input ?? Data()).write(to: inputURL)

        let process = Process()
        let output = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = try FileHandle(forWritingTo: errorURL)
        process.standardInput = try FileHandle(forReadingFrom: inputURL)
        try process.run()

        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
            throw SimctlError(arguments: reportedArguments, status: process.terminationStatus, message: message)
        }
        return data
    }
}
