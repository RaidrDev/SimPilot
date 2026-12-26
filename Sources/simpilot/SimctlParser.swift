import Foundation

enum SimctlParser {
    private struct DeviceList: Decodable {
        struct Device: Decodable {
            let udid: String
            let name: String
            let state: String
            let isAvailable: Bool?
            let dataPathSize: Int64?
            let logPathSize: Int64?
            let deviceTypeIdentifier: String?
        }
        let devices: [String: [Device]]
    }

    /// Parses `simctl list -j devices`, newest runtime first.
    static func devices(from data: Data) throws -> [SimDevice] {
        let list = try JSONDecoder().decode(DeviceList.self, from: data)
        return list.devices.flatMap { runtime, devices in
            devices.map {
                SimDevice(
                    udid: $0.udid, name: $0.name, runtimeIdentifier: runtime, state: $0.state,
                    isAvailable: $0.isAvailable ?? false,
                    diskSize: ($0.dataPathSize ?? 0) + ($0.logPathSize ?? 0),
                    deviceType: $0.deviceTypeIdentifier)
            }
        }
        .sorted {
            let runtimes = $0.runtimeName.compare($1.runtimeName, options: .numeric)
            if runtimes != .orderedSame { return runtimes == .orderedDescending }
            let names = $0.name.localizedStandardCompare($1.name)
            return names == .orderedSame ? $0.udid < $1.udid : names == .orderedAscending
        }
    }

    struct Runtime {
        struct DeviceType: Decodable {
            let name: String
            let identifier: String
        }
        let identifier: String
        let deviceTypes: [DeviceType]
    }

    /// The usable iOS runtimes in `simctl list -j runtimes`, newest first.
    static func runtimes(from data: Data) throws -> [Runtime] {
        struct List: Decodable {
            struct Entry: Decodable {
                let identifier: String
                let version: String
                let isAvailable: Bool?
                let supportedDeviceTypes: [Runtime.DeviceType]?
            }
            let runtimes: [Entry]
        }
        return try JSONDecoder().decode(List.self, from: data).runtimes
            .filter { $0.isAvailable == true && $0.identifier.contains("SimRuntime.iOS-") }
            .sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
            .map { Runtime(identifier: $0.identifier, deviceTypes: $0.supportedDeviceTypes ?? []) }
    }

    /// Parses `simctl listapps` (an old-style property list) keeping only user-installed apps.
    static func userApps(from data: Data) throws -> [SimApp] {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let entries = plist as? [String: [String: Any]] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return entries.compactMap { bundleIdentifier, info -> SimApp? in
            // SimPilot's runner is a tool, not one of the user's apps.
            guard info["ApplicationType"] as? String == "User",
                  !bundleIdentifier.hasPrefix(RunnerStore.bundlePrefix)
            else { return nil }
            let name = [info["CFBundleDisplayName"], info["CFBundleName"]]
                .compactMap { $0 as? String }
                .first { !$0.isEmpty }
            return SimApp(
                bundleIdentifier: bundleIdentifier, name: name ?? bundleIdentifier,
                version: marketingVersion(of: info), bundlePath: info["Path"] as? String)
        }
        .sorted {
            let names = $0.name.localizedStandardCompare($1.name)
            return names == .orderedSame ? $0.bundleIdentifier < $1.bundleIdentifier : names == .orderedAscending
        }
    }

    /// `listapps` only reports the build number, so the version comes from the app's Info.plist.
    private static func marketingVersion(of info: [String: Any]) -> String? {
        let key = "CFBundleShortVersionString"
        if let version = info[key] as? String { return version }
        guard let path = info["Path"] as? String else { return nil }
        let plist = URL(fileURLWithPath: path).appendingPathComponent("Info.plist")
        return NSDictionary(contentsOf: plist)?[key] as? String
    }
}
