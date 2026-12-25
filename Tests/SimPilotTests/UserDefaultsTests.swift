import XCTest
@testable import simpilot

final class UserDefaultsTests: XCTestCase {
    private let values: [String: Any] = [
        "flag": true, "count": 3, "name": "Ada", "blob": Data([1, 2]), "list": [1, 2, 3],
    ]

    private func writePlist(_ format: PropertyListSerialization.PropertyListFormat) throws -> URL {
        let file = try temporaryDirectory(for: self).appendingPathComponent("com.x.plist")
        try PropertyListSerialization.data(fromPropertyList: values, format: format, options: 0).write(to: file)
        return file
    }

    private func device(booted: Bool) -> SimDevice {
        SimDevice(udid: "U", name: "U", runtimeIdentifier: iosRuntime,
                  state: booted ? "Booted" : "Shutdown", isAvailable: true, diskSize: 0)
    }

    func testPlistPath() {
        XCTAssertEqual(
            UserDefaultsStore.plistURL(container: URL(fileURLWithPath: "/c"), bundleIdentifier: "com.x").path,
            "/c/Library/Preferences/com.x.plist")
    }

    func testAPlistLinkedOutOfTheContainerIsRefused() throws {
        let root = try temporaryDirectory(for: self)
        let container = root.appendingPathComponent("container")
        let preferences = container.appendingPathComponent("Library/Preferences")
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        XCTAssertNoThrow(try UserDefaultsStore.containedPlistURL(container: container, bundleIdentifier: "com.x"))
        let plist = preferences.appendingPathComponent("com.x.plist")
        let outside = root.appendingPathComponent("outside.plist")
        // Dangling first, then pointing at a real file.
        try FileManager.default.createSymbolicLink(at: plist, withDestinationURL: outside)
        XCTAssertThrowsError(try UserDefaultsStore.containedPlistURL(container: container, bundleIdentifier: "com.x"))
        try Data().write(to: outside)
        XCTAssertThrowsError(try UserDefaultsStore.containedPlistURL(container: container, bundleIdentifier: "com.x"))
    }

    func testReadsAndRemovesKeysKeepingTheFormat() throws {
        for format in [PropertyListSerialization.PropertyListFormat.binary, .xml] {
            let file = try writePlist(format)
            let entries = try UserDefaultsStore.entries(from: Data(contentsOf: file))
            XCTAssertEqual(entries.map(\.key), ["blob", "count", "flag", "list", "name"])
            XCTAssertEqual(entries.map(\.preview), ["Data (2 B)", "3", "true", "Array (3)", "Ada"])

            try UserDefaultsStore.removeKey("flag", fromFileAt: file)

            var written = PropertyListSerialization.PropertyListFormat.openStep
            let after = try XCTUnwrap(PropertyListSerialization.propertyList(
                from: Data(contentsOf: file), format: &written) as? [String: Any])
            XCTAssertEqual(after.count, 4)
            XCTAssertNil(after["flag"])
            XCTAssertEqual(written, format)
        }
    }

    func testBootedDeviceGoesThroughItsOwnDefaults() async throws {
        let fake = FakeSimctl()
        let exported = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        fake.handler = { _ in exported }
        let store = UserDefaultsStore(simctl: fake)
        let file = URL(fileURLWithPath: "/c/com.x.plist")

        let entries = try await store.entries(at: file, device: device(booted: true))
        try await store.delete("a key", at: file, device: device(booted: true))

        XCTAssertEqual(entries.count, 5)
        XCTAssertEqual(fake.commands, [
            ["spawn", "U", "defaults", "export", "/c/com.x.plist", "-"],
            ["spawn", "U", "defaults", "delete", "/c/com.x.plist", "a key"],
        ])
    }

    func testShutdownDeviceEditsTheFileWithoutRunningAnything() async throws {
        let fake = FakeSimctl()
        let store = UserDefaultsStore(simctl: fake)
        let file = try writePlist(.binary)

        try await store.delete("name", at: file, device: device(booted: false))
        let entries = try await store.entries(at: file, device: device(booted: false))
        let missing = try await store.entries(
            at: file.appendingPathExtension("none"), device: device(booted: false))

        XCTAssertEqual(entries.map(\.key), ["blob", "count", "flag", "list"])
        XCTAssertEqual(missing, [])
        XCTAssertEqual(fake.commands, [])
    }
}
