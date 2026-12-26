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
        // What was typed and what was on screen is nobody else's business.
        try PrivateFiles.folder(folder)
        try PrivateFiles.write(JSONEncoder().encode(session), to: file(udid))
    }

    func forget(_ udid: String) {
        try? FileManager.default.removeItem(at: file(udid))
    }
}

/// A flow is a text file with one `simpilot` command per line.
enum FlowFile {
    /// Stands in a flow for what was typed in a password field; `run` reads it from the
    /// environment. Only names with this prefix, so a flow can't read any other variable.
    static let secretPrefix = "SIMPILOT_SECRET_"

    /// A name no earlier step uses: each password typed gets its own, even in the same field, as a
    /// wrong one and then the right one are not the same.
    static func secretName(for target: String, after steps: [[String]]) -> String {
        let plain = target.uppercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "_" }
            .joined().trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        // Nothing is left of a name in another script.
        let base = secretPrefix + (plain.isEmpty ? "PASSWORD" : plain)
        let taken = Set(steps.joined().compactMap(secret))
        var name = base, number = 2
        while taken.contains(name) {
            name = "\(base)_\(number)"
            number += 1
        }
        return name
    }

    /// The variable a word such as `${SIMPILOT_SECRET_PASSWORD}` names.
    static func secret(in word: String) -> String? {
        guard word.range(of: "^\\$\\{\(secretPrefix)[A-Z0-9_]*\\}$", options: .regularExpression) != nil
        else { return nil }
        return String(word.dropFirst(2).dropLast())
    }

    static func line(_ words: [String]) -> String {
        words.map { word in
            let plain = !word.isEmpty && !word.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "\\" })
            return plain ? word : "\"" + word.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\r\n", with: "\\r\\n")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r") + "\""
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
                word.append(character == "n" ? "\n" : character == "r" ? "\r" : character)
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
        // Only real line ends: other separators can be part of a typed text.
        try text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
            .map(String.init).enumerated().compactMap { index, raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line == "#" || line.hasPrefix("# ") { return nil }
            return (index + 1, try words(line))
        }
    }
}

/// Folders and files only their owner can read.
enum PrivateFiles {
    static func folder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
