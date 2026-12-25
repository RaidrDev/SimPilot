import Foundation

struct DefaultsEntry: Identifiable, Equatable, Sendable {
    let key: String
    let preview: String

    var id: String { key }
}

/// Reads and edits `Library/Preferences/<bundle id>.plist` in an app's data container.
///
/// On a booted simulator the file alone lies: `cfprefsd` caches preferences, writes them late
/// and would write a deleted key back. So a booted device is asked through its own `defaults`
/// tool, pointed at that same file. The file is edited directly only when nothing caches it.
struct UserDefaultsStore: Sendable {
    let simctl: SimctlExecuting

    static func plistURL(container: URL, bundleIdentifier: String) -> URL {
        container.appendingPathComponent("Library/Preferences/\(bundleIdentifier).plist")
    }

    func entries(at plist: URL, device: SimDevice) async throws -> [DefaultsEntry] {
        let data: Data
        if device.isBooted {
            data = try await simctl.run(["spawn", device.udid, "defaults", "export", plist.path, "-"])
        } else {
            guard FileManager.default.fileExists(atPath: plist.path) else { return [] }
            data = try Data(contentsOf: plist)
        }
        return try Self.entries(from: data)
    }

    func delete(_ key: String, at plist: URL, device: SimDevice) async throws {
        if device.isBooted {
            try await simctl.run(["spawn", device.udid, "defaults", "delete", plist.path, key])
        } else {
            try Self.removeKey(key, fromFileAt: plist)
        }
    }

    static func entries(from data: Data) throws -> [DefaultsEntry] {
        try dictionary(from: data).0
            .map { DefaultsEntry(key: $0.key, preview: preview(of: $0.value)) }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
    }

    static func removeKey(_ key: String, fromFileAt url: URL) throws {
        var (values, format) = try dictionary(from: Data(contentsOf: url))
        values[key] = nil
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: format, options: 0)
        try data.write(to: url, options: .atomic)
    }

    private static func dictionary(
        from data: Data
    ) throws -> ([String: Any], PropertyListSerialization.PropertyListFormat) {
        var format = PropertyListSerialization.PropertyListFormat.binary
        let plist = try PropertyListSerialization.propertyList(from: data, format: &format)
        guard let values = plist as? [String: Any] else { throw CocoaError(.propertyListReadCorrupt) }
        return (values, format)
    }

    static func preview(of value: Any) -> String {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            return number.boolValue ? "true" : "false"
        case let number as NSNumber:
            return number.stringValue
        case let string as String:
            return String(string.prefix(200))
        case let date as Date:
            return date.ISO8601Format()
        case let data as Data:
            return "Data (\(data.count) B)"
        case let array as [Any]:
            return "Array (\(array.count))"
        case let dictionary as [String: Any]:
            return "Dictionary (\(dictionary.count))"
        default:
            return String(describing: value)
        }
    }
}
