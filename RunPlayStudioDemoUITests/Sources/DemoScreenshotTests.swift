import XCTest

/// Captures a real RunPlay Studio window for the README.
///
/// This is a local demo-assets tool, not part of the Studio unit-test suite or
/// CI. `scripts/generate-demo-assets.sh` writes a context file under `.build/`
/// and invokes this target through the `RunPlayStudioDemoScreenshots` scheme.
@MainActor
final class DemoScreenshotTests: XCTestCase {
    private struct Context: Decodable {
        let outputDirectory: String
        let libraryRoot: String
    }

    private func loadContext() throws -> Context {
        let relativePath = ".build/runplay-demo-screenshots.json"
        var candidates: [URL] = []
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent() // Sources
        for _ in 0..<4 {
            candidates.append(directory.appendingPathComponent(relativePath))
            directory.deleteLastPathComponent()
        }
        candidates.append(
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent(relativePath)
        )
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw NSError(
                domain: "DemoScreenshotTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "missing \(relativePath); run scripts/generate-demo-assets.sh"]
            )
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(Context.self, from: data)
    }

    func testCaptureAppWindow() throws {
        let context = try loadContext()
        let outputDirectory = URL(fileURLWithPath: context.outputDirectory, isDirectory: true)
        let libraryRoot = URL(fileURLWithPath: context.libraryRoot, isDirectory: true)
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: libraryRoot)
        try fileManager.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let app = XCUIApplication()
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES",
            "-AppleInterfaceStyle", "Dark",
            "-AppleLanguages", "(en-US)",
            "-AppleLocale", "en_US",
            "-runplay.sidebarVisibility", "all",
        ]
        app.launchEnvironment["RUNPLAY_LIBRARY_ROOT"] = libraryRoot.path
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
        let screenshot = window.screenshot()
        let destination = outputDirectory.appendingPathComponent("demo-app-window.png")
        try screenshot.pngRepresentation.write(to: destination, options: .atomic)
        XCTAssertGreaterThan(try Data(contentsOf: destination).count, 10_000)
    }
}
