import XCTest

/// No menu button speaks the name of its SF Symbol.
///
/// Only the running app shows what macOS gives VoiceOver for a SwiftUI `Menu`,
/// so this is a UI test. Like the screenshot test it is run by hand, not in CI;
/// see docs/accessibility-audit.md.
nonisolated final class MenuAccessibilityTests: XCTestCase {
    @MainActor func testMenuButtonsDoNotSpeakTheirSymbolNames() throws {
        let app = try XCUIApplication.launchedWithSampleLibrary()

        // The Route Color menu is on the Overview tab of a run.
        let overview = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Overview"))
            .firstMatch
        if !overview.waitForExistence(timeout: 10) {
            app.staticTexts["Morning Park Run"].firstMatch.click()
        }
        XCTAssertTrue(overview.waitForExistence(timeout: 30), "the workout detail tabs should be visible")
        overview.click()

        assertMenu("Route Color", in: app, doesNotSpeak: ["paint", "palette"])
        assertMenu("Import", in: app, doesNotSpeak: ["plus", "add"])
        assertMenu("Export", in: app, doesNotSpeak: ["square", "arrow", "share", "chevron"])

        // The route filter is in the Personal Heatmap workspace.
        app.typeKey("h", modifierFlags: [.command, .shift])
        assertMenu("Route filter", in: app, doesNotSpeak: ["point", "curve", "down", "top", "bottom", "corner"])
    }

    /// On macOS an element's `title` is its AXTitle and its `label` is its
    /// AXDescription, where the symbol name appears.
    @MainActor private func assertMenu(_ name: String, in app: XCUIApplication, doesNotSpeak symbolWords: [String]) {
        let menu = app.menuButtons
            .matching(NSPredicate(format: "title == %@ OR label == %@", name, name))
            .firstMatch
        guard menu.waitForExistence(timeout: 30) else {
            return XCTFail("no menu button is named \(name)")
        }
        let spoken = "title '\(menu.title)', description '\(menu.label)'"
        for word in symbolWords {
            XCTAssertFalse(spoken.localizedCaseInsensitiveContains(word), "\(name) speaks its symbol: \(spoken)")
        }
    }
}
