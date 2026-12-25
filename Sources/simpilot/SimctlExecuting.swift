import Foundation

/// Runs `simctl` subcommands. Everything that touches a simulator goes through here,
/// so tests can swap in a fake and never reach the Mac's real devices.
protocol SimctlExecuting: Sendable {
    /// - Returns: standard output of `xcrun simctl <arguments>`.
    /// - Throws: `SimctlError` when the command exits with a non-zero status.
    @discardableResult
    func run(_ arguments: [String], input: Data?) async throws -> Data
}

extension SimctlExecuting {
    @discardableResult
    func run(_ arguments: [String]) async throws -> Data {
        try await run(arguments, input: nil)
    }
}

struct SimctlError: LocalizedError, Equatable {
    let arguments: [String]
    let status: Int32
    let message: String

    var errorDescription: String? {
        let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? "simctl \(arguments.first ?? "") (\(status))" : detail
    }
}
