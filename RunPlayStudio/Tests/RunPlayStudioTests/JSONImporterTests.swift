import Foundation
import Testing

@Suite struct JSONImporterTests {

    /// Each bundled demo run states its timing three ways: timestamps,
    /// `elapsedSeconds`, and `speedMetersPerSecond`. They must describe one
    /// run, because analysis rebuilds elapsed time from the timestamps while the
    /// smoothed speed that the charts and replay show comes from the speed field.
    @Test(arguments: ["sample_run.json", "fixtures/comparison_park_run.json"])
    func testBundledRunTimingFieldsDescribeOneRun(_ path: String) throws {
        let data = try Data(contentsOf: resourceURL(path))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let metadata = try #require(object["metadata"] as? [String: Any])
        let points = try #require(object["routePoints"] as? [[String: Any]])
        let formatter = ISO8601DateFormatter()
        func date(_ value: Any?) throws -> Date {
            try #require((value as? String).flatMap(formatter.date(from:)))
        }
        func number(_ point: [String: Any], _ key: String) throws -> Double {
            try #require(point[key] as? Double, Comment(rawValue: key))
        }

        let start = try date(points.first?["timestamp"])
        #expect(try date(metadata["startDate"]) == start)
        #expect(try date(metadata["endDate"]) == date(points.last?["timestamp"]))

        var previousElapsed = 0.0
        for (index, point) in points.enumerated() {
            let elapsed = try date(point["timestamp"]).timeIntervalSince(start)
            #expect(try number(point, "elapsedSeconds") == elapsed, "point \(index)")
            if index > 0 {
                #expect(elapsed > previousElapsed, "point \(index)")
                let distance = try number(point, "distanceFromStartMeters")
                    - number(points[index - 1], "distanceFromStartMeters")
                let segmentSpeed = distance / (elapsed - previousElapsed)
                #expect(
                    try abs(number(point, "speedMetersPerSecond") - segmentSpeed) <= segmentSpeed / 100,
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
