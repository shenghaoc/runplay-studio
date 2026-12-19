import XCTest
import Foundation
import RunPlayCore
import RunPlayPlatform

/// Writes the synthetic performance fixtures: a marathon-length GPX route and
/// a library of synthetic workouts that includes it.
///
/// Skipped unless `RUNPLAY_PERF_FIXTURES=1`. `scripts/generate-perf-fixtures.sh`
/// is the entry point; it sets the variables below and never runs in CI.
///
/// - `RUNPLAY_PERF_FIXTURES_DIR`: output directory (required). It receives
///   `gpx/` (one file per workout, `marathon.gpx` first) and `library/` (a
///   library root for `RUNPLAY_LIBRARY_ROOT`).
/// - `RUNPLAY_PERF_FIXTURES_WORKOUTS`: library size, default 500.
///
/// Every value is generated from a fixed seed, so two runs write the same GPX
/// bytes. Workout and route-point IDs are random, so library files differ.
/// No real workout data is read or written.
final class PerformanceFixtureGenerator: XCTestCase {

    /// 15,000 one-second samples at 2.8 m/s cover about 42 km.
    static let marathonPointCount = 15_000
    static let marathonSpeed = 2.8
    static let defaultWorkoutCount = 500

    func testGeneratePerformanceFixtures() async throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(
            environment["RUNPLAY_PERF_FIXTURES"] == "1",
            "Set RUNPLAY_PERF_FIXTURES=1"
        )
        let outputPath = try XCTUnwrap(
            environment["RUNPLAY_PERF_FIXTURES_DIR"],
            "Set RUNPLAY_PERF_FIXTURES_DIR"
        )
        let workoutCount = Int(environment["RUNPLAY_PERF_FIXTURES_WORKOUTS"] ?? "")
            ?? Self.defaultWorkoutCount
        XCTAssertGreaterThan(workoutCount, 0)

        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        let gpxDirectory = output.appendingPathComponent("gpx", isDirectory: true)
        let libraryRoot = output.appendingPathComponent("library", isDirectory: true)
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: libraryRoot.path) else {
            XCTFail("Refusing to add to an existing library at \(libraryRoot.path)")
            return
        }
        try fileManager.createDirectory(at: gpxDirectory, withIntermediateDirectories: true)

        let store = FileWorkoutLibraryStore(rootURL: libraryRoot)
        try store.ensureDirectoriesExist()
        let library = WorkoutLibraryStoreActor(store: store)

        var marathonPointCount = 0
        for index in 0..<workoutCount {
            let spec = SyntheticRunSpec.make(index: index)
            let url = gpxDirectory.appendingPathComponent(spec.fileName)
            try SyntheticGPXWriter.gpx(for: spec).write(to: url, atomically: true, encoding: .utf8)
            let workout = try WorkoutImporterFactory.importWorkout(from: url)
            if index == 0 { marathonPointCount = workout.routePoints.count }
            // The marathon is selected, so a launch opens it in the detail view.
            try await library.addWorkout(workout, select: index == 0)
        }

        print("\n<!-- BEGIN RUNPLAY PERF FIXTURES -->")
        print("gpx: \(gpxDirectory.path)")
        print("library: \(libraryRoot.path)")
        print("workouts: \(workoutCount)")
        print("marathon route points: \(marathonPointCount)")
        print("<!-- END RUNPLAY PERF FIXTURES -->")
        XCTAssertEqual(marathonPointCount, Self.marathonPointCount)
    }
}

/// The shape of one synthetic run. Index 0 is the marathon; the others are
/// 30 to 90 minute runs, one every two days before it.
private struct SyntheticRunSpec {
    let fileName: String
    let name: String
    let start: Date
    let pointCount: Int
    let speed: Double
    let seed: UInt64

    /// 2026-01-04T07:00:00Z, fixed so GPX bytes are reproducible.
    static let marathonStart = Date(timeIntervalSince1970: 1_767_510_000)

    static func make(index: Int) -> SyntheticRunSpec {
        guard index > 0 else {
            return SyntheticRunSpec(
                fileName: "marathon.gpx",
                name: "Synthetic Marathon",
                start: marathonStart,
                pointCount: PerformanceFixtureGenerator.marathonPointCount,
                speed: PerformanceFixtureGenerator.marathonSpeed,
                seed: 0x5EED_0000
            )
        }
        var random = SplitMix64(seed: 0x5EED_0000 &+ UInt64(index))
        return SyntheticRunSpec(
            fileName: String(format: "run-%03d.gpx", index),
            name: "Synthetic Run \(index)",
            start: marathonStart.addingTimeInterval(-Double(index) * 2 * 86_400),
            pointCount: 1_800 + Int(random.next() % 3_601),
            speed: 2.6 + random.unit() * 0.8,
            seed: random.next()
        )
    }
}

/// Builds GPX 1.1 text with Garmin TrackPointExtension heart rate and cadence.
private enum SyntheticGPXWriter {
    /// Synthetic origin: a city park area, not a recorded location.
    static let originLatitude = 47.37
    static let originLongitude = 8.54
    static let metersPerDegreeLatitude = 111_320.0

    static func gpx(for spec: SyntheticRunSpec) -> String {
        var random = SplitMix64(seed: spec.seed)
        var lines: [String] = []
        lines.reserveCapacity(spec.pointCount + 12)
        lines.append(header(name: spec.name, start: spec.start))

        let metersPerDegreeLongitude = metersPerDegreeLatitude * cos(originLatitude * .pi / 180)
        var north = 0.0
        var east = 0.0
        var heading = random.unit() * 2 * .pi
        let formatter = ISO8601DateFormatter()
        for second in 0..<spec.pointCount {
            // A slow wandering heading keeps the route smooth and loop-like.
            heading += (random.unit() - 0.5) * 0.08
            let step = spec.speed * (0.9 + random.unit() * 0.2)
            north += cos(heading) * step
            east += sin(heading) * step
            let t = Double(second)
            let point = SyntheticPoint(
                latitude: originLatitude + north / metersPerDegreeLatitude,
                longitude: originLongitude + east / metersPerDegreeLongitude,
                elevation: 420 + 25 * sin(t / 900) + 8 * sin(t / 170),
                time: formatter.string(from: spec.start.addingTimeInterval(t)),
                heartRate: Int(min(185, 128 + t / 300 + 6 * sin(t / 240))),
                cadence: 84 + Int(random.next() % 5)
            )
            lines.append(point.trackPoint)
        }
        lines.append("    </trkseg>\n  </trk>\n</gpx>\n")
        return lines.joined(separator: "\n")
    }

    private static func header(name: String, start: Date) -> String {
        let time = ISO8601DateFormatter().string(from: start)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RunPlay Studio synthetic perf fixture" \
        xmlns="http://www.topografix.com/GPX/1/1" \
        xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
          <metadata><name>\(name)</name><time>\(time)</time></metadata>
          <trk>
            <name>\(name)</name>
            <type>running</type>
            <trkseg>
        """
    }
}

private struct SyntheticPoint {
    let latitude: Double
    let longitude: Double
    let elevation: Double
    let time: String
    let heartRate: Int
    let cadence: Int

    var trackPoint: String {
        let lat = String(format: "%.7f", latitude)
        let lon = String(format: "%.7f", longitude)
        let ele = String(format: "%.1f", elevation)
        return "      <trkpt lat=\"\(lat)\" lon=\"\(lon)\"><ele>\(ele)</ele><time>\(time)</time>"
            + "<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>\(heartRate)</gpxtpx:hr>"
            + "<gpxtpx:cad>\(cadence)</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions></trkpt>"
    }
}

/// Deterministic 64-bit generator (SplitMix64), so fixtures are reproducible
/// without depending on the platform's random number generator.
private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func unit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
}
