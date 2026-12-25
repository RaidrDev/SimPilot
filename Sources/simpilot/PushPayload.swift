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
        guard data.count <= maxBytes else { throw Problem.tooLarge }
        return data
    }
}
