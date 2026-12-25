import Foundation

struct DeepLink: Codable, Hashable, Sendable {
    var name: String
    var url: String
}

struct PushPreset: Codable, Hashable, Sendable {
    var name: String
    /// The payload as JSON text, kept as the user wrote it.
    var payload: String
}

struct AppPresets: Codable, Equatable, Sendable {
    var deepLinks: [DeepLink] = []
    var pushPresets: [PushPreset] = []

    /// Adds `other`'s entries, replacing those that share a name.
    mutating func merge(_ other: AppPresets) {
        for link in other.deepLinks { add(link) }
        for preset in other.pushPresets { add(preset) }
    }

    mutating func add(_ link: DeepLink) {
        if let index = deepLinks.firstIndex(where: { $0.name == link.name }) {
            deepLinks[index] = link
        } else {
            deepLinks.append(link)
        }
    }

    mutating func add(_ preset: PushPreset) {
        if let index = pushPresets.firstIndex(where: { $0.name == preset.name }) {
            pushPresets[index] = preset
        } else {
            pushPresets.append(preset)
        }
    }
}

enum PushPayload {
    static let maxBytes = 4096

    static let template = """
    {
      "aps": {
        "alert": {
          "title": "SimPilot",
          "body": "Hello from SimPilot"
        },
        "badge": 1,
        "sound": "default"
      }
    }
    """

    enum Problem: LocalizedError, Equatable {
        case notJSON, missingAPS, tooLarge

        var errorDescription: String? {
            switch self {
            case .notJSON: String(localized: "The payload is not a valid JSON object.")
            case .missingAPS: String(localized: "The payload needs an \"aps\" object.")
            case .tooLarge: String(localized: "The payload is larger than 4096 bytes.")
            }
        }
    }

    /// The rules `simctl push` enforces, checked first to give a readable message.
    static func validate(_ text: String) throws -> Data {
        let data = Data(text.utf8)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Problem.notJSON
        }
        guard object["aps"] is [String: Any] else { throw Problem.missingAPS }
        let compact = minified(data)
        guard compact.count <= maxBytes else { throw Problem.tooLarge }
        return compact
    }

    /// Drops the whitespace between tokens of valid JSON. Re-encoding would rewrite numbers.
    private static func minified(_ json: Data) -> Data {
        var result = Data(capacity: json.count)
        var inString = false
        var escaped = false
        for byte in json {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
            } else if byte == UInt8(ascii: "\"") {
                inString = true
            } else if [0x20, 0x09, 0x0A, 0x0D].contains(byte) {
                continue
            }
            result.append(byte)
        }
        return result
    }
}

/// A `.simpilot.json` file that a team keeps next to its project:
///
/// ```json
/// { "apps": { "com.example.app": {
///     "deepLinks": [{ "name": "Profile", "url": "example://profile" }],
///     "pushPresets": [{ "name": "Hello", "payload": { "aps": { "alert": "Hi" } } }]
/// } } }
/// ```
enum ProjectFile {
    static let maxBytes = 1_000_000

    struct TooLargeError: LocalizedError {
        var errorDescription: String? { String(localized: "The file is larger than 1 MB.") }
    }

    /// Reads at most one byte past the limit, however big the file is.
    static func read(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw TooLargeError() }
        return data
    }

    private struct File: Decodable {
        let apps: [String: App]

        struct App: Decodable {
            let deepLinks: [DeepLink]?
            let pushPresets: [Push]?
        }

        struct Push: Decodable {
            let name: String
            let payload: JSONValue
        }
    }

    private enum JSONValue: Codable {
        case null, bool(Bool), integer(Int64), number(Double), string(String)
        case array([JSONValue]), object([String: JSONValue])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() { self = .null }
            else if let value = try? container.decode(Bool.self) { self = .bool(value) }
            else if let value = try? container.decode(Int64.self) { self = .integer(value) }
            else if let value = try? container.decode(Double.self) { self = .number(value) }
            else if let value = try? container.decode(String.self) { self = .string(value) }
            else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
            else { self = .object(try container.decode([String: JSONValue].self)) }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .null: try container.encodeNil()
            case .bool(let value): try container.encode(value)
            case .integer(let value): try container.encode(value)
            case .number(let value): try container.encode(value)
            case .string(let value): try container.encode(value)
            case .array(let value): try container.encode(value)
            case .object(let value): try container.encode(value)
            }
        }
    }

    static func parse(_ data: Data) throws -> [String: AppPresets] {
        let file = try JSONDecoder().decode(File.self, from: data)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try file.apps.mapValues { app in
            AppPresets(
                deepLinks: app.deepLinks ?? [],
                pushPresets: try (app.pushPresets ?? []).map {
                    PushPreset(name: $0.name, payload: String(decoding: try encoder.encode($0.payload), as: UTF8.self))
                })
        }
    }
}

/// Saved favorites and push presets, keyed by bundle identifier, in one JSON file.
struct PresetStore {
    let file: URL
    private(set) var apps: [String: AppPresets] = [:]

    static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SimPilot/presets.json")
    }

    /// A file that exists but cannot be read is set aside, not overwritten by the next save.
    init(file: URL) {
        self.file = file
        guard let data = try? Data(contentsOf: file) else { return }
        do {
            apps = try JSONDecoder().decode([String: AppPresets].self, from: data)
        } catch {
            let backup = file.appendingPathExtension("damaged")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: file, to: backup)
        }
    }

    func presets(for bundleIdentifier: String) -> AppPresets {
        apps[bundleIdentifier] ?? AppPresets()
    }

    mutating func update(_ bundleIdentifier: String, _ change: (inout AppPresets) -> Void) throws {
        var presets = presets(for: bundleIdentifier)
        change(&presets)
        apps[bundleIdentifier] = presets
        try save()
    }

    mutating func importProject(_ data: Data) throws -> Int {
        let imported = try ProjectFile.parse(data)
        for (bundleIdentifier, presets) in imported {
            var merged = self.presets(for: bundleIdentifier)
            merged.merge(presets)
            apps[bundleIdentifier] = merged
        }
        try save()
        return imported.count
    }

    private func save() throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(apps).write(to: file, options: .atomic)
    }
}
