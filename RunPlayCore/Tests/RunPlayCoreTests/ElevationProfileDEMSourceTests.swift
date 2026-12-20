import Foundation
import XCTest
@testable import RunPlayCore

/// Elevation analysis reads a point's DEM elevation in place of its recorded
/// altitude, and a switch between the two sources ends one elevation run and
/// starts the next, so the offset between sources never becomes ascent,
/// descent, or a climb highlight.
final class ElevationProfileDEMSourceTests: XCTestCase {
    func testDEMElevationIsTheAnalysedAltitudeWhereverPresent() {
        let points = makePoints(count: 40) { index in
            (recorded: 100 + Double(index), dem: (10..<30).contains(index) ? 500 : nil)
        }
        let profile = ElevationProfile(routePoints: points)

        for (index, sample) in profile.samples.enumerated() {
            let fromDEM = (10..<30).contains(index)
            XCTAssertEqual(sample.sourceAltitudeIsDEM, fromDEM, "point \(index)")
            if fromDEM {
                XCTAssertEqual(sample.correctedAltitudeMeters, 500, "point \(index)")
            } else {
                XCTAssertEqual(try XCTUnwrap(sample.correctedAltitudeMeters), 100 + Double(index), accuracy: 1)
            }
        }
        XCTAssertEqual(profile.sourceCounts, ElevationSourceCounts(demPointCount: 20, recordedPointCount: 20))
    }

    func testNonFiniteDEMReadsAsAbsent() {
        let points = makePoints(count: 12) { index in
            (recorded: index == 4 ? nil : 100, dem: [Double.nan, .infinity, -.infinity][index % 3])
        }
        let profile = ElevationProfile(routePoints: points)

        XCTAssertFalse(profile.samples.contains(where: \.sourceAltitudeIsDEM))
        XCTAssertEqual(profile.sourceCounts, ElevationSourceCounts(demPointCount: 0, recordedPointCount: 11))
        XCTAssertEqual(profile.samples[0].correctedAltitudeMeters, 100)
    }

    /// The step between recorded altitude at 100 m and DEM at 130 m is 30 m
    /// either way; only a single-source route may count it.
    func testASourceSwitchEndsTheRunSoTheStepIsNotAscent() throws {
        let demPlateau = makePoints(count: 60) { index in
            (recorded: 100, dem: (20..<40).contains(index) ? 130 : nil)
        }
        let profile = ElevationProfile(routePoints: demPlateau)
        XCTAssertTrue(profile.hasMeaningfulElevation)
        XCTAssertEqual(profile.totalAscentMeters, 0)
        XCTAssertEqual(profile.totalDescentMeters, 0)

        let distance = { (index: Int) in demPlateau[index].distanceFromStartMeters }
        XCTAssertFalse(profile.hasContinuousReliableElevation(from: distance(10), to: distance(30)))
        XCTAssertTrue(profile.hasContinuousReliableElevation(from: distance(21), to: distance(38)))
        XCTAssertNil(
            profile.correctedAltitude(atDistance: (distance(19) + distance(20)) / 2),
            "no interpolation across the switch"
        )

        let recordedPlateau = makePoints(count: 60) { index in
            (recorded: (20..<40).contains(index) ? 130 : 100, dem: nil)
        }
        let recorded = ElevationProfile(routePoints: recordedPlateau)
        XCTAssertEqual(try XCTUnwrap(recorded.totalAscentMeters), 30, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(recorded.totalDescentMeters), 30, accuracy: 0.5)
    }

    /// Where DEM ends and recorded altitude 30 m higher takes over, a climb
    /// window must not find a 30 m climb; the same altitudes from one source
    /// are a real climb.
    func testBiggestClimbIgnoresTheStepAtASourceSwitch() throws {
        let switched = makeWorkout(count: 201) { index in
            (recorded: 100, dem: index <= 100 ? 70 : nil)
        }
        let switchedSegments = SegmentDetector.detectSegments(from: switched)
        XCTAssertFalse(switchedSegments.contains { $0.type == .biggestClimb })
        XCTAssertFalse(switchedSegments.contains { $0.type == .biggestDescent })

        let singleSource = makeWorkout(count: 201) { index in
            (recorded: index <= 100 ? 70 : 100, dem: nil)
        }
        let climb = try XCTUnwrap(SegmentDetector.detectSegments(from: singleSource).first { $0.type == .biggestClimb })
        XCTAssertEqual(try XCTUnwrap(climb.elevationDeltaMeters), 30, accuracy: 0.5)
    }

    /// The source rule is an input mapping and nothing more: a route with DEM
    /// builds the same profile as a DEM-free copy whose altitude is the
    /// analysed one and whose route segment breaks wherever a segment or the
    /// altitude source changes. One route holds each pair of (segment change,
    /// source switch) once, and one finite DEM elevation outside the plausible
    /// range.
    func testDEMRoutesMatchSubstitutedAltitudeAndSplitSegments() throws {
        let points = Self.mixedSourceRoute()
        let native = try ElevationProfile.build(
            routePoints: points,
            policy: .runningDefault,
            isCancelled: { false }
        )
        let substituted = try ElevationProfile.build(
            routePoints: Self.substitutedInput(points),
            policy: .runningDefault,
            isCancelled: { false }
        )
        let built = native.profile
        let expected = substituted.profile

        // One run per continuity group; the segment change that is also a
        // source switch (point 6) starts exactly one new run.
        XCTAssertEqual(
            built.runIdentifiers,
            [0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, nil, 4, 4, 5, 5]
        )
        // The 12,000 m DEM elevation is the analysed altitude: it is rejected
        // by range, and the recorded 111 m does not replace it.
        XCTAssertEqual(native.rejectedAltitudeCount, 1)
        XCTAssertTrue(built.samples[11].sourceAltitudeWasRejected)
        XCTAssertNil(built.samples[11].correctedAltitudeMeters)

        XCTAssertEqual(built.samples.count, expected.samples.count)
        XCTAssertEqual(native.rejectedAltitudeCount, substituted.rejectedAltitudeCount)
        XCTAssertEqual(built.hasMeaningfulElevation, expected.hasMeaningfulElevation)
        XCTAssertTrue(Self.near(built.totalAscentMeters, expected.totalAscentMeters))
        XCTAssertTrue(Self.near(built.totalDescentMeters, expected.totalDescentMeters))
        XCTAssertEqual(built.runIdentifiers, expected.runIdentifiers)
        let builtSnapshot = built.segmentDetectionSnapshot()
        let expectedSnapshot = expected.segmentDetectionSnapshot()
        XCTAssertEqual(builtSnapshot.reliableIntervalCounts, expectedSnapshot.reliableIntervalCounts)
        XCTAssertEqual(builtSnapshot.reliableRunIdentifiers, expectedSnapshot.reliableRunIdentifiers)
        for (index, (builtSample, expectedSample)) in zip(built.samples, expected.samples).enumerated() {
            let label = "point \(index)"
            XCTAssertTrue(Self.near(builtSample.correctedAltitudeMeters, expectedSample.correctedAltitudeMeters), label)
            XCTAssertEqual(builtSample.sourceAltitudeWasRejected, expectedSample.sourceAltitudeWasRejected, label)
            XCTAssertTrue(Self.near(builtSample.cumulativeAscentMeters, expectedSample.cumulativeAscentMeters), label)
            XCTAssertTrue(Self.near(builtSample.cumulativeDescentMeters, expectedSample.cumulativeDescentMeters), label)
        }
    }

    // MARK: - Helpers

    private func makePoints(
        count: Int,
        spacing: Double = 10,
        altitudes: (Int) -> (recorded: Double?, dem: Double?)
    ) -> [RoutePoint] {
        (0..<count).map { index in
            let values = altitudes(index)
            let distance = Double(index) * spacing
            return RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 700_000_000 + distance / 3),
                latitude: 46.44 + distance / 111_000,
                longitude: 7.3,
                altitudeMeters: values.recorded,
                demAltitudeMeters: values.dem,
                distanceFromStartMeters: distance,
                elapsedSeconds: distance / 3,
                speedMetersPerSecond: 3,
                paceSecondsPerKilometer: 1_000 / 3.0
            )
        }
    }

    private func makeWorkout(
        count: Int,
        altitudes: (Int) -> (recorded: Double?, dem: Double?)
    ) -> RunWorkout {
        RunWorkout(
            metadata: WorkoutMetadata(name: "Source switch"),
            source: .fit,
            routePoints: makePoints(count: count, altitudes: altitudes)
        )
    }

    /// Sixteen points, 10 m apart. Recorded altitude rises 1 m per point from
    /// 100 m; each row is (route segment, DEM elevation).
    private static func mixedSourceRoute() -> [RoutePoint] {
        let rows: [(segment: Int, dem: Double?)] = [
            // 0-2: recorded; no segment change and no source switch.
            (0, nil),
            (0, nil),
            (0, nil),
            // 3: source switch only (recorded to DEM); 4-5: no change inside a DEM run.
            (0, 140),
            (0, 141),
            (0, 142),
            // 6: segment change and source switch at once.
            (1, nil),
            (1, nil),
            (1, nil),
            // 9: segment change only.
            (2, nil),
            (2, nil),
            // 11: source switch; a finite DEM elevation above the plausible range.
            (2, 12_000),
            (2, 150),
            (2, 151),
            // 14: a non-finite DEM elevation reads as absent, so a switch back to recorded.
            (2, .infinity),
            (2, nil)
        ]
        return rows.enumerated().map { index, row in
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 700_000_000 + Double(index)),
                latitude: 46.44,
                longitude: 7.3,
                altitudeMeters: 100 + Double(index),
                demAltitudeMeters: row.dem,
                distanceFromStartMeters: Double(index) * 10,
                routeSegmentIndex: row.segment
            )
        }
    }

    /// The analysed altitude as recorded altitude, and a new route segment at
    /// every segment or source change; no DEM field.
    private static func substitutedInput(_ points: [RoutePoint]) -> [RoutePoint] {
        var group = 0
        var mapped: [RoutePoint] = []
        for (index, point) in points.enumerated() {
            let dem = point.demAltitudeMeters.flatMap { $0.isFinite ? $0 : nil }
            if index > 0 {
                let previous = points[index - 1]
                let previousDEM = previous.demAltitudeMeters.map(\.isFinite) ?? false
                if point.routeSegmentIndex != previous.routeSegmentIndex || (dem != nil) != previousDEM {
                    group += 1
                }
            }
            var copy = point
            copy.altitudeMeters = dem ?? point.altitudeMeters
            copy.demAltitudeMeters = nil
            copy.routeSegmentIndex = group
            mapped.append(copy)
        }
        return mapped
    }

    private static func near(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return near(a, b)
        default: return false
        }
    }

    private static func near(_ a: Double, _ b: Double) -> Bool {
        a == b || abs(a - b) <= max(1e-9, abs(b) * 1e-12)
    }
}
