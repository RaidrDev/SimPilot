import XCTest
@testable import simpilot

final class PushTests: XCTestCase {
    func testPushValidation() throws {
        XCTAssertNoThrow(try PushPayload.validate(#"{"aps":{"alert":"Hi"}}"#))
        let cases: [(String, PushPayload.Problem)] = [
            ("{", .notJSON), ("[1]", .notJSON), (#"{"a":1}"#, .missingAPS), (#"{"aps":1}"#, .missingAPS),
            (#"{"aps":{},"x":"\#(String(repeating: "a", count: 4096))"}"#, .tooLarge),
        ]
        for (text, problem) in cases {
            XCTAssertThrowsError(try PushPayload.validate(text)) {
                XCTAssertEqual($0 as? PushPayload.Problem, problem)
            }
        }
    }
}
