import XCTest

final class CleanupTests: XCTestCase {
    private func device(_ udid: String, _ state: String, available: Bool = true, size: Int64 = 0) -> SimDevice {
        SimDevice(udid: udid, name: udid, runtimeIdentifier: iosRuntime,
                  state: state, isAvailable: available, diskSize: size)
    }

    func testSizesAndFilters() {
        let devices = [device("a", "Booted", size: 1), device("b", "Shutdown", available: false, size: 20),
                       device("c", "Shutdown", size: 300)]
        XCTAssertEqual(DiskCleanup.totalSize(of: devices), 321)
        XCTAssertEqual(DiskCleanup.unavailable(in: devices).map(\.udid), ["b"])
        XCTAssertEqual(DiskCleanup.largestFirst(devices).map(\.udid), ["c", "b", "a"])
        XCTAssertEqual(devices.map(DiskCleanup.canDelete), [false, true, true])
        XCTAssertFalse(DiskCleanup.canDelete(device("d", "Booting")))
    }

    func testDeleteChecksTheCurrentState() async throws {
        let fake = FakeSimctl()
        fake.handler = { _ in deviceListJSON([("on", "Booted", true), ("off", "Shutdown", true)]) }
        let service = SimulatorService(simctl: fake)

        for udid in ["on", "gone"] {
            do {
                try await service.delete(udid)
                XCTFail("deleted \(udid)")
            } catch is DiskCleanup.NotShutdownError {}
        }
        XCTAssertFalse(fake.commands.contains { $0.first == "delete" })

        try await service.delete("off")
        XCTAssertEqual(fake.commands.last, ["delete", "off"])
    }
}
