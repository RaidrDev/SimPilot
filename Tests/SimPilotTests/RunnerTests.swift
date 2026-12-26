import XCTest
@testable import simpilot

final class RunnerScreenTests: XCTestCase {
    private func screen(_ json: String) throws -> RunnerScreen {
        try RunnerScreen(answer: Data(json.utf8), runner: RunnerEndpoint(port: 1, token: "t"))
    }

    func testReadsWhatTheRunnerAnswers() throws {
        let screen = try screen(#"""
        {"app":"com.x","elements":[
          {"kind":"field","label":"","value":"Email","identifier":"email","enabled":true,"erase":0,
           "x":200,"y":100,"width":300,"height":40},
          {"kind":"switch","label":"Sound","value":"1","identifier":"","enabled":false,"x":200,"y":160,
           "width":300,"height":40},
          {"kind":"other","label":"keyboard shown"}]}
        """#)
        XCTAssertEqual(screen.elements.map(\.description), [
            "field #email =\"Email\"", "switch \"Sound\" =\"1\" (disabled)", "other \"keyboard shown\"",
        ])
        XCTAssertEqual(screen.places[0].y, 100)
        XCTAssertThrowsError(try screen.press(2, anyway: false), "a summary line has nowhere to be tapped")
    }

    func testASwitchIsFlippedAtItsControl() throws {
        let screen = try screen(#"""
        {"elements":[
          {"kind":"switch","label":"Sound","x":200,"y":160,"width":300,"height":40},
          {"kind":"button","label":"Save","x":200,"y":260,"width":300,"height":40}]}
        """#)
        XCTAssertEqual(try screen.touchPoint(0).x, 320)
        XCTAssertEqual(try screen.touchPoint(1).x, 200)
    }

    func testSaysWhatIsSelected() throws {
        let screen = try screen(#"{"elements":[{"kind":"button","label":"All","selected":true}]}"#)
        XCTAssertEqual(screen.elements[0].description, "button \"All\" (selected)")
    }

    func testAnUnknownKindIsRefused() {
        XCTAssertThrowsError(try screen(#"{"elements":[{"kind":"hologram","label":"x"}]}"#))
    }

    func testTheRunnersOwnAppsAreNotListed() throws {
        let entry = #"<dict><key>ApplicationType</key><string>User</string></dict>"#
        let plist = "<plist><dict><key>com.x</key>\(entry)"
            + "<key>dev.raidr.simpilot.runner.host</key>\(entry)"
            + "<key>dev.raidr.simpilot.runner.tests.xctrunner</key>\(entry)</dict></plist>"
        XCTAssertEqual(try SimctlParser.userApps(from: Data(plist.utf8)).map(\.bundleIdentifier), ["com.x"])
    }
}
