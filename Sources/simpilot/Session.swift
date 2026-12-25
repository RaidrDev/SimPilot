import Foundation

/// What SimPilot remembers about one simulator between two commands.
struct Session: Codable, Sendable {
    /// The app being driven, and the name of its process.
    var app: String?
    var process: String?
    /// The screen the caller last read, which `@n` refers to.
    var seen: [UIElement] = []
    /// The successful steps since the app was launched, ready to save as a flow.
    var steps: [[String]] = []
}

struct SessionStore: Sendable {
    let folder: URL

    init(registry: ClaimRegistry) {
        folder = registry.file.deletingLastPathComponent().appendingPathComponent("sessions", isDirectory: true)
    }

    private func file(_ udid: String) -> URL { folder.appendingPathComponent("\(udid).json") }

    func load(_ udid: String) -> Session {
        (try? JSONDecoder().decode(Session.self, from: Data(contentsOf: file(udid)))) ?? Session()
    }

    func save(_ session: Session, for udid: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(session).write(to: file(udid), options: .atomic)
    }

    func forget(_ udid: String) {
        try? FileManager.default.removeItem(at: file(udid))
    }
}

/// A flow is a text file with one `simpilot` command per line.
enum FlowFile {
    static func line(_ words: [String]) -> String {
        words.map { word in
            let plain = !word.isEmpty && !word.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "\\" })
            return plain ? word : "\"" + word.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }.joined(separator: " ")
    }

    /// Splits like a shell would, for double quotes and backslashes only.
    static func words(_ line: String) throws -> [String] {
        var words: [String] = []
        var word = ""
        var started = false
        var quoted = false
        var escaped = false
        for character in line {
            if escaped {
                word.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
                started = true
            } else if character == "\"" {
                quoted.toggle()
                started = true
            } else if character.isWhitespace, !quoted {
                if started { words.append(word) }
                word = ""
                started = false
            } else {
                word.append(character)
                started = true
            }
        }
        guard !quoted, !escaped else { throw UIError(message: "Unfinished quote in: \(line)") }
        if started { words.append(word) }
        return words
    }

    /// Numbered steps, skipping blank lines and comments (`# …`; `#name` is an identifier).
    static func steps(_ text: String) throws -> [(number: Int, words: [String])] {
        try text.components(separatedBy: .newlines).enumerated().compactMap { index, raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line == "#" || line.hasPrefix("# ") { return nil }
            return (index + 1, try words(line))
        }
    }
}
