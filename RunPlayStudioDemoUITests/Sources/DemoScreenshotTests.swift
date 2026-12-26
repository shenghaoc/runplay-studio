import XCTest

/// Captures the RunPlay Studio windows for the README.
///
/// This is a local demo-assets tool, not part of the Studio unit-test suite or
/// CI. The commands in docs/demo-assets.md run it through the
/// `RunPlayStudioDemoScreenshots` scheme and pass the library directory in
/// the test runner's environment. The runner is sandboxed and cannot write to
/// the output directory, so they export the attached screenshots.
nonisolated final class DemoScreenshotTests: XCTestCase {
    /// The Overview map of a run, coloured by heart rate, part way through
    /// its replay.
    @MainActor func testCaptureAppWindow() throws {
        // Wide enough for the run's whole name beside its metrics.
        let app = try launch(windowFrame: "40 40 1400 880")
        let overview = tab("Overview", in: app)
        if !overview.waitForExistence(timeout: 10) {
            app.staticTexts["Morning Park Run"].firstMatch.click()
        }
        XCTAssertTrue(overview.waitForExistence(timeout: 30), "the workout detail tabs should be visible")
        overview.click()

        try moveSlider("Elapsed replay time", to: 0.45, in: app)
        let map = try waitForMap("Workout route map", in: app)

        // The fitted route starts under the heart-rate legend, so move the map.
        let grab = map.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.75))
        grab.click(
            forDuration: 0.2, thenDragTo: grab.withOffset(CGVector(dx: 50, dy: -25)),
            withVelocity: .slow, thenHoldForDuration: 0.5
        )
        _ = try waitForMap("Workout route map", in: app)
        attachWindow(named: "demo-app-window", in: app)
    }

    /// The comparison of the two bundled runs at one distance.
    @MainActor func testCaptureComparisonWindow() throws {
        // The comparison is taller than the screen. At this size, its end
        // starts with the alignment controls, so scrolling there cuts nothing.
        let app = try launch(windowFrame: "40 40 1400 850")
        let compare = app.toolbars.buttons["Compare"].firstMatch
        XCTAssertTrue(compare.waitForExistence(timeout: 30), "a run should be open")
        compare.click()

        try moveSlider("Distance along route", to: 0.45, in: app)
        // From the margin beside the content: over the map a scroll zooms.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.6))
            .withOffset(CGVector(dx: -6, dy: 0))
            .scroll(byDeltaX: 0, deltaY: -1000)
        // The scroll bar stays while the pointer is on it.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.09, dy: 0.8)).hover()
        _ = try waitForMap("Comparison route map", in: app)
        attachWindow(named: "demo-compare-window", in: app)
    }

    /// Launches the app in Light. The window frame is the one AppKit would
    /// restore, on a 1512×949 pt visible screen. All of these arguments set
    /// preferences for this launch only.
    @MainActor private func launch(windowFrame: String) throws -> XCUIApplication {
        try .launchedWithSampleLibrary(arguments: [
            "-NSWindow Frame main", "\(windowFrame) 0 0 1512 949 ",
            "-NSRequiresAquaSystemAppearance", "YES",
            "-routeColorMode", "heartRate",
            "-routeMapStyle", "standard",
        ])
    }

    @MainActor private func tab(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    @MainActor private func moveSlider(_ name: String, to position: CGFloat, in app: XCUIApplication) throws {
        let slider = app.sliders.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 30), "no slider is named \(name)")
        slider.adjust(toNormalizedSliderPosition: position)
    }

    /// Waits until the map has its tiles and has stopped changing.
    ///
    /// MapKit does not say when tiles are drawn. A map without them is almost
    /// one colour, so its PNG is far smaller for its area than a drawn one.
    @MainActor private func waitForMap(_ name: String, in app: XCUIApplication) throws -> XCUIElement {
        let map = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 30), "no map is named \(name)")
        let deadline = Date(timeIntervalSinceNow: 90)
        var previous = Data()
        var unchanged = 0
        while Date.now < deadline {
            let png = map.screenshot().pngRepresentation
            let bytesPerPoint = Double(png.count) / Double(map.frame.width * map.frame.height)
            print("\(name): \(bytesPerPoint) bytes per square point")
            unchanged = png == previous && bytesPerPoint > 1 ? unchanged + 1 : 0
            if unchanged == 3 { return map }
            previous = png
            Thread.sleep(forTimeInterval: 2)
        }
        struct MapNotDrawn: Error {}
        XCTFail("\(name) did not load its tiles and settle")
        throw MapNotDrawn()
    }

    @MainActor private func attachWindow(named name: String, in app: XCUIApplication) {
        app.activate()
        let attachment = XCTAttachment(
            data: app.windows.firstMatch.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png"
        )
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
