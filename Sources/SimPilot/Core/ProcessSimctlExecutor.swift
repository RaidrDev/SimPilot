import Foundation

/// Runs `simctl` with `posix_spawn`: Foundation's `Process` rewrites arguments in decomposed
/// Unicode, so a `UserDefaults` key with accents would no longer match.
struct ProcessSimctlExecutor: SimctlExecuting {
    var executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    var leadingArguments = ["simctl"]
    /// Overrides the per-command limit.
    var timeout: TimeInterval?

    /// A command that hangs must not leave the controls disabled for good.
    static func defaultTimeout(for command: String?) -> TimeInterval {
        switch command {
        case "bootstatus": 600
        case "delete": 300
        default: 60
        }
    }

    func run(_ arguments: [String], input: Data?) async throws -> Data {
        let executable = executableURL.path
        let allArguments = [executable] + leadingArguments + arguments
        let limit = timeout ?? Self.defaultTimeout(for: arguments.first)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try Self.execute(
                        executable, allArguments, input: input, timeout: limit, reportedArguments: arguments)
                })
            }
        }
    }

    private static func execute(
        _ executable: String, _ arguments: [String], input: Data?, timeout: TimeInterval,
        reportedArguments: [String]
    ) throws -> Data {
        // All three streams go through files: nothing to drain, so nothing can fill up and hang.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("SimPilot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let inputURL = scratch.appendingPathComponent("stdin")
        let outputURL = scratch.appendingPathComponent("stdout")
        let errorURL = scratch.appendingPathComponent("stderr")
        try (input ?? Data()).write(to: inputURL)

        let pid = try spawn(executable, arguments, input: inputURL, output: outputURL, error: errorURL)
        let watchdog = Watchdog(pid: pid)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { watchdog.fire() }
        // Waits without reaping, so the pid can't be reused while the watchdog may still use it.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
        let timedOut = watchdog.finish()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}

        if timedOut {
            throw SimctlError(
                arguments: reportedArguments, status: -1,
                message: String(localized: "simctl \(reportedArguments.first ?? "") didn't answer and was stopped."))
        }
        // The exit code, or 128 plus the signal that killed it.
        let code = status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        guard code == 0 else {
            let message = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
            throw SimctlError(arguments: reportedArguments, status: code, message: message)
        }
        return try Data(contentsOf: outputURL)
    }

    private static func spawn(
        _ executable: String, _ arguments: [String], input: URL, output: URL, error: URL
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, input.path, O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, output.path, O_WRONLY | O_CREAT, 0o600)
        posix_spawn_file_actions_addopen(&actions, 2, error.path, O_WRONLY | O_CREAT, 0o600)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own process group, so a timeout takes its children with it.
        // And no blocked or ignored signals inherited from the thread that spawns it.
        var blocked = sigset_t()
        sigemptyset(&blocked)
        posix_spawnattr_setsigmask(&attributes, &blocked)
        var defaulted = sigset_t()
        sigfillset(&defaulted)
        sigdelset(&defaulted, SIGKILL)
        sigdelset(&defaulted, SIGSTOP)
        posix_spawnattr_setsigdefault(&attributes, &defaulted)
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP
                | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attributes, 0)

        let argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }
        var pid = pid_t()
        let result = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EINVAL) }
        return pid
    }

    private final class Watchdog: @unchecked Sendable {
        private let lock = NSLock()
        private let pid: pid_t
        private var isFinished = false
        private var didFire = false

        init(pid: pid_t) { self.pid = pid }

        func fire() {
            lock.withLock {
                guard !isFinished else { return }
                didFire = true
                kill(-pid, SIGKILL)
            }
        }

        /// Returns whether it had to kill the process.
        func finish() -> Bool {
            lock.withLock {
                isFinished = true
                return didFire
            }
        }
    }
}
