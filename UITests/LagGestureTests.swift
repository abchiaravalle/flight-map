import XCTest

/// Drives real touch gestures on the map for the lag measurement (tools/lag_test.sh records the screen meanwhile).
/// Drags (no fling), a fling with its deceleration, and pinch zooms, each followed by a pause.
final class LagGestureTests: XCTestCase {
    func testGestures() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTest", "YES", "-sample", "YES", "-lagTest", "YES", "-sampleStress", "1500"]
        app.launch()
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 10))
        sleep(7)
        func pt(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { map.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        // Steady drags.
        pt(0.65, 0.45).press(forDuration: 0.05, thenDragTo: pt(0.35, 0.45), withVelocity: .slow, thenHoldForDuration: 0.1)
        sleep(1)
        pt(0.35, 0.45).press(forDuration: 0.05, thenDragTo: pt(0.65, 0.45), withVelocity: .default, thenHoldForDuration: 0.1)
        sleep(1)
        pt(0.5, 0.55).press(forDuration: 0.05, thenDragTo: pt(0.5, 0.35), withVelocity: .fast, thenHoldForDuration: 0.1)
        sleep(1)
        pt(0.5, 0.35).press(forDuration: 0.05, thenDragTo: pt(0.5, 0.55), withVelocity: .fast, thenHoldForDuration: 0.1)
        sleep(1)
        // Fling: release while moving, the map keeps gliding.
        pt(0.6, 0.45).press(forDuration: 0.02, thenDragTo: pt(0.45, 0.45), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(2)
        // Pinch in and out.
        map.pinch(withScale: 1.8, velocity: 1.5)
        sleep(1)
        map.pinch(withScale: 0.55, velocity: -1.5)
        sleep(2)
    }
}
