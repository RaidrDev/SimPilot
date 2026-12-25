import XCTest

final class PlacementTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1400, height: 900)
    private let panel = CGSize(width: 280, height: 500)

    private func origin(simulatorAt x: CGFloat, width: CGFloat = 400, y: CGFloat = 50) -> CGPoint {
        SidePanelPlacement.origin(
            panel: panel, beside: CGRect(x: x, y: y, width: width, height: 800), in: screen)
    }

    func testRightThenLeftThenInsideTheScreen() {
        XCTAssertEqual(origin(simulatorAt: 100), CGPoint(x: 512, y: 350))
        XCTAssertEqual(origin(simulatorAt: 900), CGPoint(x: 608, y: 350))
        XCTAssertEqual(origin(simulatorAt: 100, width: 1200).x, 1120)
    }

    func testStaysOnScreenVertically() {
        XCTAssertEqual(origin(simulatorAt: 100, y: 400).y, 400)
        XCTAssertEqual(origin(simulatorAt: 100, y: -600).y, 0)
    }

    func testWindowServerCoordinatesAreFlipped() {
        XCTAssertEqual(
            SidePanelPlacement.appKitRect(
                fromWindowServer: CGRect(x: 10, y: 20, width: 100, height: 200), primaryScreenHeight: 900),
            CGRect(x: 10, y: 680, width: 100, height: 200))
    }
}

final class SidePanelVisibilityTests: XCTestCase {
    private func visible(
        _ state: inout SidePanelVisibility, simulatorIsFront: Bool, hasWindow: Bool = true
    ) -> Bool {
        state.isVisible(
            followsSimulator: true, hasWindow: hasWindow, simulatorIsFront: simulatorIsFront,
            isOurs: false, hasQuestion: false)
    }

    func testOpeningByHandWorksWithAnotherAppInFront() {
        var state = SidePanelVisibility()
        state.openedByHand = true
        XCTAssertTrue(visible(&state, simulatorIsFront: false))
        XCTAssertTrue(visible(&state, simulatorIsFront: false), "and stays")
        XCTAssertTrue(visible(&state, simulatorIsFront: true))
        XCTAssertFalse(visible(&state, simulatorIsFront: false), "once following, the window decides")
    }
}
