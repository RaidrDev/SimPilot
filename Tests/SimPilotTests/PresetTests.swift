import XCTest

final class PresetTests: XCTestCase {
    private let project = Data("""
    {"apps":{"com.x":{
      "deepLinks":[{"name":"Home","url":"x://home"}],
      "pushPresets":[{"name":"Hi","payload":{"aps":{"alert":"Hi","badge":1,"content-available":true},"id":9007199254740993}}]
    },"com.y":{}}}
    """.utf8)

    func testProjectFileKeepsPayloadTypes() throws {
        let apps = try ProjectFile.parse(project)
        XCTAssertEqual(apps["com.x"]?.deepLinks, [DeepLink(name: "Home", url: "x://home")])
        XCTAssertEqual(apps["com.y"], AppPresets())
        let payload = try XCTUnwrap(apps["com.x"]?.pushPresets.first?.payload)
        XCTAssertNoThrow(try PushPayload.validate(payload))
        XCTAssertTrue(payload.contains("\"badge\" : 1"))
        XCTAssertTrue(payload.contains("\"content-available\" : true"))
        XCTAssertTrue(payload.contains("9007199254740993"))
    }

    func testBrokenProjectFile() {
        XCTAssertThrowsError(try ProjectFile.parse(Data(#"{"deepLinks":[]}"#.utf8)))
    }

    func testStoreSavesMergesAndReloads() throws {
        let file = try temporaryDirectory(for: self).appendingPathComponent("sub/presets.json")
        var store = PresetStore(file: file)
        try store.update("com.x") {
            $0.add(DeepLink(name: "Home", url: "x://old"))
            $0.add(DeepLink(name: "Mine", url: "x://mine"))
        }
        XCTAssertEqual(try store.importProject(project), 2)

        let reloaded = PresetStore(file: file).presets(for: "com.x")
        XCTAssertEqual(reloaded.deepLinks.map(\.url), ["x://home", "x://mine"])
        XCTAssertEqual(reloaded.pushPresets.map(\.name), ["Hi"])
        XCTAssertEqual(PresetStore(file: file).presets(for: "unknown"), AppPresets())
    }

    func testDamagedFileIsSetAside() throws {
        let file = try temporaryDirectory(for: self).appendingPathComponent("presets.json")
        try Data("oops".utf8).write(to: file)
        XCTAssertEqual(PresetStore(file: file).apps, [:])
        XCTAssertEqual(try String(contentsOf: file.appendingPathExtension("damaged"), encoding: .utf8), "oops")
    }

    func testPushIsSentCompactSoIndentationDoesNotCount() throws {
        let filler = Array(repeating: "\"a b\\\" \"", count: 300).joined(separator: ",\n        ")
        let pretty = "{\n  \"aps\": { \"alert\": 0.1 },\n  \"x\": [\n        \(filler)\n  ]\n}"
        XCTAssertGreaterThan(pretty.utf8.count, PushPayload.maxBytes)
        let sent = String(decoding: try PushPayload.validate(pretty), as: UTF8.self)
        XCTAssertTrue(sent.hasPrefix(#"{"aps":{"alert":0.1},"x":["a b\" ","#), sent)
    }

    func testHugeImportsAreRefused() throws {
        let file = try temporaryDirectory(for: self).appendingPathComponent("big.json")
        try Data(count: ProjectFile.maxBytes + 1).write(to: file)
        XCTAssertThrowsError(try ProjectFile.read(file)) { XCTAssertTrue($0 is ProjectFile.TooLargeError) }
    }

    func testPushValidation() throws {
        XCTAssertNoThrow(try PushPayload.validate(PushPayload.template))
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
