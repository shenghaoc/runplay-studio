import XCTest

final class JSONImporterTests: XCTestCase {

    /// The bundled demo run states its timing three ways: timestamps,
    /// `elapsedSeconds`, and `speedMetersPerSecond`. They must describe one
    /// run, because analysis rebuilds elapsed time from the timestamps while
    /// Route Replay reads its pace from the speed field.
    func testSampleFixtureTimingFieldsDescribeOneRun() throws {
        let data = try Data(contentsOf: resourceURL("sample_run.json"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let metadata = try XCTUnwrap(object["metadata"] as? [String: Any])
        let points = try XCTUnwrap(object["routePoints"] as? [[String: Any]])
        let formatter = ISO8601DateFormatter()
        func date(_ value: Any?) throws -> Date {
            try XCTUnwrap((value as? String).flatMap(formatter.date(from:)))
        }
        func number(_ point: [String: Any], _ key: String) throws -> Double {
            try XCTUnwrap(point[key] as? Double, key)
        }

        let start = try date(points.first?["timestamp"])
        XCTAssertEqual(try date(metadata["startDate"]), start)
        XCTAssertEqual(try date(metadata["endDate"]), try date(points.last?["timestamp"]))

        var previousElapsed = 0.0
        for (index, point) in points.enumerated() {
            let elapsed = try date(point["timestamp"]).timeIntervalSince(start)
            XCTAssertEqual(try number(point, "elapsedSeconds"), elapsed, "point \(index)")
            if index > 0 {
                XCTAssertGreaterThan(elapsed, previousElapsed, "point \(index)")
                let distance = try number(point, "distanceFromStartMeters")
                    - number(points[index - 1], "distanceFromStartMeters")
                let segmentSpeed = distance / (elapsed - previousElapsed)
                XCTAssertEqual(
                    try number(point, "speedMetersPerSecond"),
                    segmentSpeed,
                    accuracy: segmentSpeed / 100,
                    "point \(index)"
                )
            }
            previousElapsed = elapsed
        }
    }

    // MARK: - Helpers

    private func resourceURL(_ path: String) -> URL {
        let testFile = URL(filePath: #filePath)
        return testFile
            .deletingLastPathComponent()  // JSONImporterTests
            .deletingLastPathComponent()  // RunPlayStudioTests
            .deletingLastPathComponent()  // Tests
            .appendingPathComponent("Resources")
            .appendingPathComponent(path)
    }
}
