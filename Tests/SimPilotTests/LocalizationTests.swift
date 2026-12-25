import XCTest

final class LocalizationTests: XCTestCase {
    func testEveryStringHasASpanishTranslation() throws {
        let catalog = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SimPilot/Localizable.xcstrings")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])
        XCTAssertFalse(strings.isEmpty)
        for (key, entry) in strings where entry["shouldTranslate"] as? Bool != false {
            XCTAssertNotNil((entry["localizations"] as? [String: Any])?["es"], "no Spanish for “\(key)”")
        }
    }
}
