import XCTest

/// The keyboard works the Apple Health review: Space toggles the focused row,
/// Escape cancels and Return imports.
///
/// Only the running app delivers real key presses, so this is a UI test. It is
/// run by hand, not in CI; see docs/accessibility-audit.md. The export it opens
/// holds two invented runs.
nonisolated final class AppleHealthKeyboardTests: XCTestCase {
    private static let export = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "../Fixtures/apple-health-export.zip")
        .standardizedFileURL

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor func testSpaceTogglesEscapeCancelsAndReturnImports() throws {
        let app = try XCUIApplication.launchedWithSampleLibrary()
        let bothChecked = app.buttons["Import 2 Workouts"].firstMatch
        let oneChecked = app.buttons["Import 1 Workout"].firstMatch

        openReview(in: app)
        focusFirstRow(in: app)
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(oneChecked.waitForExistence(timeout: 10), "Space should uncheck the focused row only")
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(bothChecked.waitForExistence(timeout: 10), "Space should check the row again")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(bothChecked.waitForNonExistence(timeout: 10), "Escape should close the review")

        openReview(in: app)
        focusFirstRow(in: app)
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(oneChecked.waitForExistence(timeout: 10), "the reopened review should start checked")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 30), "Return should import")
        XCTAssertFalse(oneChecked.exists, "the review should have given way to the report")

        // The report also has Done after a failed import, so start the app
        // again and look for the runs in the library list. The checked
        // run lasts 50 minutes, the unchecked one 25.
        app.launch()
        let checkedRun = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Elapsed 50:00")).firstMatch
        XCTAssertTrue(checkedRun.waitForExistence(timeout: 60), "the checked run should be saved")
        let uncheckedRun = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Elapsed 25:00")).firstMatch
        XCTAssertFalse(uncheckedRun.exists, "the unchecked run should not be saved")
    }

    @MainActor private func openReview(in app: XCUIApplication) {
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Import Apple Health Export…"].firstMatch.click()

        let open = app.buttons.matching(NSPredicate(format: "identifier == 'OKButton' OR title == 'Open'")).firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20), "the open panel should appear")
        // Go to Folder takes the whole path, so the panel's folder is irrelevant.
        app.typeKey("g", modifierFlags: [.command, .shift])
        let goToWindow = app.sheets["GoToWindow"]
        XCTAssertTrue(goToWindow.waitForExistence(timeout: 10), "the Go to Folder sheet should appear")
        let pathField = goToWindow.textFields["PathTextField"]
        XCTAssertTrue(pathField.waitForExistence(timeout: 10), "the Go to Folder path field should appear")
        pathField.click()
        pathField.typeKey("a", modifierFlags: [.command])
        pathField.typeText(Self.export.path(percentEncoded: false))
        for _ in 0..<3 {
            app.typeKey(.return, modifierFlags: [])
            if goToWindow.waitForNonExistence(timeout: 3) { break }
        }
        XCTAssertFalse(goToWindow.exists, "Go to Folder should close after confirming the path")
        let enabled = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: open)
        wait(for: [enabled], timeout: 10)
        open.click()

        XCTAssertTrue(
            app.buttons["Import 2 Workouts"].firstMatch.waitForExistence(timeout: 30),
            "the review should list both runs, checked"
        )
    }

    /// Clicks the first row's text, not its checkbox, so the table has the
    /// focus and the row is selected.
    @MainActor private func focusFirstRow(in app: XCUIApplication) {
        let cell = app.sheets.firstMatch.staticTexts["Running"].firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 10), "the first row should show its type")
        cell.click()
    }
}
