import Foundation

enum DiskCleanup {
    struct NotShutdownError: LocalizedError {
        var errorDescription: String? {
            String(localized: "Only a shut down simulator can be deleted.")
        }
    }

    static func canDelete(_ device: SimDevice) -> Bool { device.isShutdown }

    static func unavailable(in devices: [SimDevice]) -> [SimDevice] {
        devices.filter { !$0.isAvailable }
    }

    static func totalSize(of devices: [SimDevice]) -> Int64 {
        devices.reduce(0) { $0 + $1.diskSize }
    }

    static func largestFirst(_ devices: [SimDevice]) -> [SimDevice] {
        devices.sorted { ($0.diskSize, $1.udid) > ($1.diskSize, $0.udid) }
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
