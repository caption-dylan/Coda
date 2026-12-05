import XCTest
final class CodaIOSUITests: XCTestCase {
    @MainActor func testLocalLibraryControls() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["localImport"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["localSearch"].exists)
    }
}
