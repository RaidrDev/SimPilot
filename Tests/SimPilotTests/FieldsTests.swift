import XCTest
@testable import simpilot

final class FieldDecisionTests: XCTestCase {
    private let code = FieldIdentity(identifier: "", label: "", placeholder: "Code")
    private let here = CGRect(x: 16, y: 100, width: 370, height: 34)
    private let below = CGRect(x: 16, y: 300, width: 370, height: 34)

    private func named(_ name: String, id: String = "") -> FieldIdentity {
        FieldIdentity(identifier: id, label: name, placeholder: nil)
    }

    func testReturnNeedsTheFocusOnTheFieldOrOnItMadeAnew() {
        XCTAssertTrue(code.takesReturn(at: here, hittable: true, focused: [(code, here)]))
        // An alert took the keyboard: nothing, or its own field, has the focus.
        XCTAssertFalse(code.takesReturn(at: here, hittable: true, focused: []))
        XCTAssertFalse(code.takesReturn(at: here, hittable: true, focused: [(named("Reason"), below)]))
        // Something lies over it, with its own field on the same spot: a cover or a layer.
        XCTAssertFalse(code.takesReturn(at: here, hittable: false, focused: [(named("CoverField"), here)]))
        XCTAssertFalse(code.takesReturn(at: here, hittable: false, focused: [(code, here)]))
        // Made anew while typing, keeping the focus, even if it moved.
        XCTAssertTrue(code.takesReturn(at: nil, hittable: false, focused: [(code, below)]))
        // The next screen's field.
        XCTAssertFalse(code.takesReturn(at: nil, hittable: false, focused: [(named("Name"), here)]))
        XCTAssertFalse(code.takesReturn(at: nil, hittable: false, focused: [(named("Code", id: "confirm"), here)]))
        // The same words on another field, while the one typed in is still there.
        XCTAssertFalse(code.takesReturn(at: here, hittable: true, focused: [(code, below)]))
        // Two fields that say nothing about themselves are not known to be one.
        XCTAssertFalse(named("").takesReturn(at: nil, hittable: false, focused: [(named(""), here)]))
    }

    func testAFieldMadeAnewByEmptyingItIsEmptied() {
        XCTAssertTrue(code.isEmptied(among: [(code, true), (named("Name"), false)]))
        XCTAssertFalse(code.isEmptied(among: [(code, false)]), "it still holds something")
        XCTAssertFalse(code.isEmptied(among: [(named("Name"), true)]), "it is gone")
        XCTAssertFalse(code.isEmptied(among: [(code, true), (code, false)]), "which one is it?")
        XCTAssertFalse(named("").isEmptied(among: [(named(""), true)]))
    }

    func testTheRunnerSaysWhetherItPressedReturn() throws {
        for pressed in [true, false] {
            let listener = try FakeListener { _ in ["pressed": pressed] }
            let screen = try RunnerScreen(
                answer: Data(#"{"elements":[]}"#.utf8), runner: RunnerEndpoint(port: listener.port, token: "t"))
            XCTAssertEqual(try screen.submitTyped(), pressed)
            withExtendedLifetime(listener) {}
        }
    }
}
