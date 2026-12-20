import XCTest

/// Captures a real RunPlay Studio window for the README.
///
/// This is a local demo-assets tool, not part of the Studio unit-test suite or
/// CI. `scripts/generate-demo-assets.sh` invokes this target through the
/// `RunPlayStudioDemoScreenshots` scheme and passes the library directory in
/// the test runner's environment. The runner is sandboxed and cannot write to
/// the output directory, so the script exports the attached screenshot.
nonisolated final class DemoScreenshotTests: XCTestCase {
    func testCaptureAppWindow() throws {
        let libraryRoot = try XCTUnwrap(
            ProcessInfo.processInfo.environment["DEMO_LIBRARY_ROOT"],
            "missing DEMO_LIBRARY_ROOT; run scripts/generate-demo-assets.sh"
        )

        let app = XCUIApplication()
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES",
            "-AppleLanguages", "(en-US)",
            "-AppleLocale", "en_US",
            "-runplay.sidebarVisibility", "all",
            "--demo-dark-appearance",
        ]
        app.launchEnvironment["RUNPLAY_LIBRARY_ROOT"] = libraryRoot
        app.launchEnvironment["TZ"] = "UTC"
        app.launchEnvironment["SWIFT_DETERMINISTIC_HASHING"] = "1"
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 60), "the app window should open")

        // The bundled synthetic runs load on an empty library. If a stale
        // scene-restored workout ID leaves no selection, clicking the sidebar
        // row selects the run and opens its detail view.
        let runTitle = app.staticTexts["Morning Park Run"].firstMatch
        XCTAssertTrue(runTitle.waitForExistence(timeout: 60), "the bundled synthetic run should load")

        let chartsTab = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Charts"))
            .firstMatch
        if !chartsTab.waitForExistence(timeout: 10) {
            runTitle.click()
        }
        XCTAssertTrue(chartsTab.waitForExistence(timeout: 30), "the workout detail tabs should be visible")
        chartsTab.click()

        // Wait for the chart's descriptive line when it is exposed, then let
        // the Swift Charts and layout settle before capturing the window.
        let chartDescription = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@", "Recorded altitude"))
            .firstMatch
        _ = chartDescription.waitForExistence(timeout: 20)
        let busyIndicator = app.progressIndicators.firstMatch
        if busyIndicator.exists {
            let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: busyIndicator)
            wait(for: [gone], timeout: 30)
        }
        Thread.sleep(forTimeInterval: 1.0)

        app.activate()
        let png = window.screenshot().pngRepresentation
        XCTAssertGreaterThan(png.count, 10_000)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "demo-app-window"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
