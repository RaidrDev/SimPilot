import XCTest

final class WindowTitleTests: XCTestCase {
    private func device(_ udid: String, _ name: String, _ runtime: String, _ state: String = "Booted") -> SimDevice {
        SimDevice(udid: udid, name: name, runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.\(runtime)",
                  state: state, isAvailable: true, diskSize: 0)
    }

    func testMatchesByNameAndRuntime() {
        let devices = [
            device("old", "iPhone 17", "iOS-18-0"), device("new", "iPhone 17", "iOS-26-2"),
            device("pro", "iPhone 17 Pro", "iOS-26-2"), device("off", "iPad", "iOS-26-2", "Shutdown"),
        ]
        func match(_ title: String) -> String? { SimulatorWindowTitle.device(for: title, in: devices)?.udid }

        XCTAssertEqual(match("iPhone 17 – iOS 18.0"), "old")
        XCTAssertEqual(match("iPhone 17 – iOS 26.2"), "new")
        XCTAssertEqual(match("iPhone 17 Pro"), "pro")
        XCTAssertNil(match("iPhone 17"), "two devices share the name")
        XCTAssertNil(match("iPad"), "a shut down device has no window")
        XCTAssertNil(match("Apple Watch"))
    }
}
