import Foundation

enum PushPayload {
    static let maxBytes = 4096

    enum Problem: LocalizedError, Equatable {
        case notJSON, missingAPS, tooLarge

        var errorDescription: String? {
            switch self {
            case .notJSON: "The payload is not a valid JSON object."
            case .missingAPS: "The payload needs an \"aps\" object."
            case .tooLarge: "The payload is larger than 4096 bytes."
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
