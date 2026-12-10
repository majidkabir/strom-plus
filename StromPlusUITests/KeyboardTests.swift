import XCTest

/// The number keyboard in Settings has no return key: it must still be possible to close it.
final class KeyboardTests: XCTestCase {
    private func settings() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "YES", "-screen", "settings"]
        app.launch()
        return app
    }

    private func openKeyboard(_ app: XCUIApplication) {
        let field = app.textFields["numberField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "number field")
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "keyboard opens")
        sleep(1)
        snap(app, "keyboard-open")
    }

    /// Pictures for the CI log (the simulator can write to the runner's /tmp).
    private func snap(_ app: XCUIApplication, _ name: String) {
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/uitest-\(name).png"))
    }

    func testDoneClosesTheKeyboard() {
        let app = settings()
        openKeyboard(app)
        let done = app.buttons["keyboardDone"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Done above the keyboard")
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "keyboard closed by Done")
        snap(app, "after-done")
    }
}
