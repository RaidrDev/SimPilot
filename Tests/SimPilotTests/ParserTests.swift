import XCTest
@testable import simpilot

final class ParserTests: XCTestCase {
    func testDevicesAreSortedWithNewestRuntimeFirst() throws {
        let json = Data("""
        {"devices":{
          "com.apple.CoreSimulator.SimRuntime.iOS-9-3":[
            {"udid":"old","name":"iPhone 6","state":"Shutdown","isAvailable":false}],
          "com.apple.CoreSimulator.SimRuntime.iOS-26-2":[
            {"udid":"b","name":"iPhone 17","state":"Shutdown","isAvailable":true,"dataPathSize":10,"logPathSize":5},
            {"udid":"a","name":"iPad Air","state":"Booted","isAvailable":true,"dataPathSize":7}]
        }}
        """.utf8)
        let devices = try SimctlParser.devices(from: json)
        XCTAssertEqual(devices.map(\.udid), ["a", "b", "old"])
        XCTAssertEqual(devices.map(\.diskSize), [7, 15, 0])
        XCTAssertEqual(devices[0].runtimeName, "iOS 26.2")
        XCTAssertTrue(devices[0].isBooted && devices[0].isIOS)
        XCTAssertFalse(devices[2].isAvailable)
    }

    func testOnlyIOSRuntimesCountAsIOS() throws {
        let data = deviceListJSON(
            [("w", "Booted", true)], runtime: "com.apple.CoreSimulator.SimRuntime.watchOS-26-2")
        XCTAssertFalse(try XCTUnwrap(SimctlParser.devices(from: data).first).isIOS)
    }

    func testUserAppsDropSystemAppsAndFallBackForNames() throws {
        let apps = try SimctlParser.userApps(from: appListPlist)
        XCTAssertEqual(apps, [
            SimApp(bundleIdentifier: "com.example.alpha", name: "Alpha App"),
            SimApp(bundleIdentifier: "com.example.zeta", name: "Zeta"),
        ])
    }

    func testUserAppsKeepVersionAndBundlePath() throws {
        let plist = Data(#"{ "a.b" = { ApplicationType = User; CFBundleVersion = "7"; Path = "/x/A.app"; }; }"#.utf8)
        XCTAssertEqual(try SimctlParser.userApps(from: plist), [
            SimApp(bundleIdentifier: "a.b", name: "a.b", version: "7", bundlePath: "/x/A.app"),
        ])
    }

    func testEmptyAndBrokenOutput() throws {
        XCTAssertEqual(try SimctlParser.userApps(from: Data("{}".utf8)), [])
        XCTAssertThrowsError(try SimctlParser.userApps(from: Data("( a )".utf8)))
        XCTAssertThrowsError(try SimctlParser.devices(from: Data("Unable to locate".utf8)))
    }
}
