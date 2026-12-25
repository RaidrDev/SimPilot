import Foundation

/// Who is using a simulator. Claims are advisory: they stop SimPilot's commands, not raw `simctl`.
struct Claim: Codable, Equatable, Sendable {
    let udid: String
    /// Usually the path of the git worktree that asked for it.
    let owner: String
    var purpose: String?
    /// SimPilot created the device for this claim, and deletes it when the claim ends.
    var temporary: Bool
    var lastUsed: Date

    static let lifetime: TimeInterval = 4 * 60 * 60

    var ownerLabel: String { Owner.label(of: owner) }

    /// Abandoned: its worktree is gone, or nothing has used it for hours.
    func isStale(now: Date, pathExists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> Bool {
        (owner.hasPrefix("/") && !pathExists(owner)) || now.timeIntervalSince(lastUsed) > Self.lifetime
    }
}

enum Owner {
    /// `SIMPILOT_OWNER`, or else the git worktree the command runs in.
    static func resolve(environment: [String: String], directory: URL) -> String {
        if let name = environment["SIMPILOT_OWNER"], !name.isEmpty { return name }
        var current = directory.standardizedFileURL
        while current.path != "/" {
            // A file in linked worktrees, a folder in the main checkout.
            if FileManager.default.fileExists(atPath: current.appendingPathComponent(".git").path) {
                return current.path
            }
            current.deleteLastPathComponent()
        }
        return directory.standardizedFileURL.path
    }

    /// `brushlock/pr76` for a path, the name itself otherwise.
    static func label(of owner: String) -> String {
        guard owner.hasPrefix("/") else { return owner }
        return owner.split(separator: "/").suffix(2).joined(separator: "/")
    }
}

/// The claims of every SimPilot process on this Mac, in one JSON file behind a file lock.
struct ClaimRegistry: Sendable {
    let file: URL

    static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> ClaimRegistry {
        let folder = environment["SIMPILOT_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("SimPilot", isDirectory: true)
        return ClaimRegistry(file: folder.appendingPathComponent("claims.json"))
    }

    /// Writes are atomic, so reading needs no lock. A missing file means no claims.
    func claims() throws -> [Claim] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([Claim].self, from: Data(contentsOf: file))
    }

    /// Reads, changes and saves with other processes held off. Throwing saves nothing.
    func update<T: Sendable>(_ change: @Sendable (inout [Claim]) async throws -> T) async throws -> T {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lock = open(file.appendingPathExtension("lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(lock) }
        // Polled so a waiting caller doesn't block a thread the holder may need to finish.
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        var claims = try claims()
        let result = try await change(&claims)
        try JSONEncoder().encode(claims).write(to: file, options: .atomic)
        return result
    }
}
