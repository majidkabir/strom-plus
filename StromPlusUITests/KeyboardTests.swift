import XCTest

/// Changing the supplier amounts in Settings: the keyboard opens, and it's gone again after Save.
final class KeyboardTests: XCTestCase {
    func testSaveClosesTheKeyboard() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "YES", "-screen", "settings"]
        app.launch()
        let row = app.buttons["addOnRow"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "supplier add-on row")
        row.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "box opens")
        snap(app, "box")
        let field = alert.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "box to type in")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "keyboard opens")
        field.typeText("\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}7")
        snap(app, "typing")
        alert.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "keyboard closed after Save")
        XCTAssertTrue(app.buttons["addOnRow"].firstMatch.label.contains("7"), "new value shown: \(app.buttons["addOnRow"].firstMatch.label)")
        snap(app, "saved")
    }

    /// Pictures for the CI log (the simulator can write to the runner's /tmp).
    private func snap(_ app: XCUIApplication, _ name: String) {
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/uitest-\(name).png"))
    }
}
