import XCTest

extension XCUIApplication {
    /// Launches the app in English on a new library inside the directory the
    /// caller passes to the runner, and waits for the two bundled synthetic
    /// runs, which load only into an empty library. A later argument replaces an
    /// earlier one for the same preference.
    @MainActor static func launchedWithSampleLibrary(arguments: [String] = []) throws -> XCUIApplication {
        let libraryRoot = try XCTUnwrap(
            ProcessInfo.processInfo.environment["DEMO_LIBRARY_ROOT"],
            "missing DEMO_LIBRARY_ROOT; see docs/accessibility-audit.md"
        )
        let app = XCUIApplication()
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES",
            "-AppleLanguages", "(en-US)",
            "-AppleLocale", "en_US",
            "-runplay.sidebarVisibility", "all",
        ] + arguments
        app.launchEnvironment["RUNPLAY_LIBRARY_ROOT"] = "\(libraryRoot)/\(UUID().uuidString)"
        app.launch()
        XCTAssertTrue(
            app.staticTexts["Morning Park Run"].firstMatch.waitForExistence(timeout: 60),
            "the bundled synthetic runs should load"
        )
        return app
    }
}
