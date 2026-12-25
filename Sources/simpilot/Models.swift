import Foundation

struct SimDevice: Identifiable, Hashable, Sendable {
    let udid: String
    let name: String
    /// For example `com.apple.CoreSimulator.SimRuntime.iOS-26-2`.
    let runtimeIdentifier: String
    let state: String
    let isAvailable: Bool
    /// Bytes used by the device's data and logs, as reported by simctl.
    let diskSize: Int64
    /// The model's identifier, such as `…SimDeviceType.iPhone-17`.
    var deviceType: String?

    var id: String { udid }
    var isBooted: Bool { state == "Booted" }
    var isShutdown: Bool { state == "Shutdown" }
    var isIOS: Bool { runtimeIdentifier.contains("SimRuntime.iOS-") }

    /// `iOS 26.2`
    var runtimeName: String {
        let tail = runtimeIdentifier.components(separatedBy: "SimRuntime.").last ?? runtimeIdentifier
        let parts = tail.split(separator: "-")
        guard parts.count > 1 else { return tail }
        return "\(parts[0]) \(parts.dropFirst().joined(separator: "."))"
    }
}

struct SimApp: Identifiable, Hashable, Sendable {
    let bundleIdentifier: String
    let name: String
    var version: String?
    /// The installed `.app` bundle on the Mac's disk, where its icon lives.
    var bundlePath: String?

    var id: String { bundleIdentifier }
}

/// The services `simctl privacy` can set.
enum PrivacyService: String, CaseIterable, Sendable {
    case all, calendar, contacts
    case contactsLimited = "contacts-limited"
    case location
    case locationAlways = "location-always"
    case photos
    case photosAdd = "photos-add"
    case mediaLibrary = "media-library"
    case microphone, motion, reminders, siri
}

enum PrivacyAction: String, CaseIterable, Sendable {
    case grant, revoke, reset
}

enum Appearance: String, CaseIterable, Sendable {
    case light, dark
}

/// The three Dynamic Type presets worth one click. `large` is the iOS default.
enum ContentSizePreset: String, CaseIterable, Sendable {
    case standard = "large"
    case larger = "extra-extra-extra-large"
    case accessibilityMax = "accessibility-extra-extra-extra-large"
}

struct AppLanguage: Hashable, Sendable {
    /// BCP 47 tag, such as `es-ES`.
    let tag: String

    static let english = AppLanguage(tag: "en-US")
    static let spanish = AppLanguage(tag: "es-ES")

    private init(tag: String) { self.tag = tag }

    /// Accepts `fr`, `pt-BR`, `pt_BR`, `zh-Hans-CN`. Returns nil for anything else.
    init?(custom: String) {
        let tag = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        let pattern = "^[A-Za-z]{2,3}(-[A-Za-z]{4})?(-([A-Za-z]{2}|[0-9]{3}))?$"
        guard tag.range(of: pattern, options: .regularExpression) != nil else { return nil }
        self.tag = tag
    }

    /// `es_ES`, `zh-Hans_CN`; a bare language stays as it is.
    var localeIdentifier: String {
        var parts = tag.split(separator: "-").map(String.init)
        guard parts.count > 1, let region = parts.last, region.count != 4 else { return tag }
        parts.removeLast()
        return parts.joined(separator: "-") + "_" + region
    }

    var launchArguments: [String] {
        ["-AppleLanguages", "(\(tag))", "-AppleLocale", localeIdentifier]
    }
}
