import XCTest

/// Real taps on the simulator, sample mode (no network): save a tail number by typing it, see it listed, remove it;
/// save a plane from its flight card; and open each bottom-bar screen.
final class SavedPlanesUITests: XCTestCase {
    func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTest", "YES", "-sample", "YES", "-resetSaved", "YES"] + extra
        app.launch()
        return app
    }

    func testAddTailNumberByTyping() {
        let app = launch()
        app.buttons["savedButton"].tap()
        XCTAssertTrue(app.staticTexts["No saved planes yet"].waitForExistence(timeout: 5))
        app.buttons["Add a tail number"].firstMatch.tap()
        let field = app.textFields["tailField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("n12345")
        app.buttons["I flew on it"].tap()
        app.buttons["Save"].tap()
        // Listed under "Planes I've flown on", normalized to uppercase.
        XCTAssertTrue(app.staticTexts["N12345"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Planes I've flown on"].exists || app.staticTexts["PLANES I'VE FLOWN ON"].exists)
        // Remove it with a swipe.
        app.staticTexts["N12345"].swipeLeft()
        app.buttons["Remove"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No saved planes yet"].waitForExistence(timeout: 5))
    }

    func testSaveFromFlightCard() {
        let app = launch(["-select", "DAL520", "-view", "34.2,-84.6,3"])
        let save = app.buttons["saveButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        // The editor opens for the new entry; keep the defaults.
        XCTAssertTrue(app.navigationBars["N120DN"].waitForExistence(timeout: 5))
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Saved"].waitForExistence(timeout: 5))
        app.buttons["Close"].firstMatch.tap()
        app.buttons["savedButton"].tap()
        XCTAssertTrue(app.staticTexts["N120DN"].waitForExistence(timeout: 5))
    }

    func testBottomBarScreensOpen() {
        let app = launch()
        app.buttons["overhead"].tap()
        XCTAssertTrue(app.navigationBars["Planes near me"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.buttons["filters"].tap()
        XCTAssertTrue(app.navigationBars["Filters"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.buttons["settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }
}
