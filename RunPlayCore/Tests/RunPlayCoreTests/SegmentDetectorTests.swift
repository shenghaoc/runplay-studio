import Foundation
import Testing
@testable import RunPlayCore

@Suite struct SegmentDetectorTests {

    // MARK: - Fastest 400m

    @Test func fastest400mStartsBetweenFiftyMetreMarks() throws {
        // 80 s for the 400 m from 2,030 m to 2,430 m, and a 7:00/km jog around
        // it. A search every 50 m can only start 20 or 30 m off.
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var elapsed = 0.0
        let points = stride(from: 0.0, through: 4_000, by: 10).map { distance in
            if distance > 0 {
                elapsed += distance > 2_030 && distance <= 2_430 ? 2 : 4.2
            }
            return segmentPoint(start: start, time: elapsed, distance: distance, segment: 0)
        }

        let segments = SegmentDetector.detectSegments(from: RunWorkout(routePoints: points))
        let fastest = try #require(segments.first { $0.type == .fastest400m })
        #expect(fastest.startDistanceMeters == 2_030)
        #expect(fastest.endDistanceMeters == 2_430)
        #expect(abs(fastest.durationSeconds - 80) < 1e-6)
    }

    // MARK: - Biggest Descent

    @Test func testBiggestDescentDetection() {
        let workout = createWorkoutWithElevation()
        let segments = SegmentDetector.detectSegments(from: workout)

        let descent = segments.first { $0.type == .biggestDescent }
        #expect(descent != nil, "Should detect biggest descent")
        if let seg = descent {
            #expect((seg.elevationDeltaMeters ?? 0) < 0, "Descent should be negative")
        }
    }

    @Test func testSegmentDetectionDoesNotTreatRouteGapAsElevationChange() {
        let start = Date()
        let workout = RunWorkout(routePoints: [
            RoutePoint(timestamp: start, latitude: 37.7749, longitude: -122.4194, altitudeMeters: 10, distanceFromStartMeters: 0, elapsedSeconds: 0, routeSegmentIndex: 0),
            RoutePoint(timestamp: start.addingTimeInterval(300), latitude: 37.7839, longitude: -122.4194, altitudeMeters: 10, distanceFromStartMeters: 1_000, elapsedSeconds: 300, routeSegmentIndex: 0),
            RoutePoint(timestamp: start.addingTimeInterval(3_600), latitude: 37.9000, longitude: -122.3000, altitudeMeters: 110, distanceFromStartMeters: 1_000, elapsedSeconds: 3_600, routeSegmentIndex: 1),
            RoutePoint(timestamp: start.addingTimeInterval(3_900), latitude: 37.9090, longitude: -122.3000, altitudeMeters: 110, distanceFromStartMeters: 2_000, elapsedSeconds: 3_900, routeSegmentIndex: 1)
        ])

        let segments = SegmentDetector.detectSegments(from: workout)

        #expect(segments.first { $0.type == .biggestClimb } == nil)
        #expect(segments.first { $0.type == .biggestDescent } == nil)
    }

    @Test func testFlatAltitudeNoiseDoesNotCreateNotableClimbOrDescent() {
        let start = Date()
        let jitter = [-1.0, 0, 1, 0]
        var points: [RoutePoint] = []
        for index in 0...200 {
            let seconds = Double(index) * 3
            let distance = Double(index) * 10
            let altitude = 100 + jitter[index % jitter.count]
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(seconds),
                latitude: 1 + distance / 111_132,
                longitude: 103,
                altitudeMeters: altitude,
                distanceFromStartMeters: distance,
                elapsedSeconds: seconds
            ))
        }

        let segments = SegmentDetector.detectSegments(from: RunWorkout(routePoints: points))

        #expect(segments.first { $0.type == .biggestClimb } == nil)
        #expect(segments.first { $0.type == .biggestDescent } == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func testHugeSuppliedDistanceUsesBoundedWindowEvaluation() {
        let start = Date()
        let workout = RunWorkout(routePoints: [
            RoutePoint(timestamp: start, latitude: 1, longitude: 103, altitudeMeters: 10, distanceFromStartMeters: 0, elapsedSeconds: 0),
            RoutePoint(timestamp: start.addingTimeInterval(100), latitude: 1.001, longitude: 103, altitudeMeters: 20, distanceFromStartMeters: 1_000_000_000, elapsedSeconds: 100)
        ])

        let segments = SegmentDetector.detectSegments(from: workout)

        #expect(segments.count <= 5)
    }

    @Test func testPauseCountsForTheFastestWindowOnly() throws {
        let start = Date()
        let workout = RunWorkout(routePoints: [
            segmentPoint(start: start, time: 0, distance: 0, segment: 0),
            segmentPoint(start: start, time: 150, distance: 500, segment: 0),
            segmentPoint(start: start, time: 1_150, distance: 500, segment: 1),
            segmentPoint(start: start, time: 1_300, distance: 1_000, segment: 1),
            segmentPoint(start: start, time: 1_600, distance: 1_500, segment: 1),
            segmentPoint(start: start, time: 1_900, distance: 2_000, segment: 1)
        ])

        // The pause is exactly at the start of the kilometre from 500 m, so it
        // stays outside: 150 s and 300 s. The kilometre from 0 m contains it.
        let segments = SegmentDetector.detectSegments(from: workout)
        let fastest = try #require(segments.first { $0.type == .fastest1km })
        #expect(abs(fastest.startDistanceMeters - 500) <= 0.001)
        #expect(abs(fastest.endDistanceMeters - 1_500) <= 0.001)
        #expect(abs(fastest.distanceMeters - 1_000) <= 0.001)
        #expect(abs(fastest.durationSeconds - 450) <= 0.001)
        #expect(abs(fastest.elapsedDurationSeconds - 450) <= 0.001)
        #expect(abs((fastest.paceSecondsPerKilometer ?? -1) - 450) <= 0.001)

        // On the elapsed clock the kilometre from 0 m would be the slowest.
        let slowest = try #require(segments.first { $0.type == .slowest1km })
        #expect(abs(slowest.startDistanceMeters - 1_000) <= 0.001)
        #expect(abs(slowest.durationSeconds - 600) <= 0.001)
        #expect(abs((slowest.paceSecondsPerKilometer ?? -1) - 600) <= 0.001)
    }

    /// The pace limits apply to the clock of each search: with a pause that
    /// takes every elapsed pace past the limit, only the slowest window stays.
    @Test func testPaceLimitsApplyToEachClock() throws {
        let start = Date()
        let segments = SegmentDetector.detectSegments(from: RunWorkout(routePoints: [
            segmentPoint(start: start, time: 0, distance: 0, segment: 0),
            segmentPoint(start: start, time: 150, distance: 500, segment: 0),
            segmentPoint(start: start, time: 2_150, distance: 500, segment: 1),
            segmentPoint(start: start, time: 2_300, distance: 1_000, segment: 1)
        ]))

        #expect(!segments.contains { $0.type == .fastest1km })
        let slowest = try #require(segments.first { $0.type == .slowest1km })
        #expect(abs((slowest.paceSecondsPerKilometer ?? -1) - 300) < 1e-6)
    }

    /// A 4 km run at 300 s/km whose third kilometre is run at 240 s/km: the
    /// fastest kilometre is that third kilometre, and the fastest 400 m lies
    /// inside it.
    @Test func testFastestKilometreIsFoundWhereItWasRun() throws {
        let start = Date()
        var seconds = 0.0
        let points = (0...40).map { index -> RoutePoint in
            let distance = Double(index) * 100
            if index > 0 {
                seconds += distance > 2_000 && distance <= 3_000 ? 24 : 30
            }
            return segmentPoint(start: start, time: seconds, distance: distance, segment: 0)
        }
        let segments = SegmentDetector.detectSegments(from: RunWorkout(routePoints: points))

        let kilometre = try #require(segments.first { $0.type == .fastest1km })
        #expect(kilometre.startDistanceMeters == 2_000)
        #expect(kilometre.endDistanceMeters == 3_000)
        #expect(abs((kilometre.paceSecondsPerKilometer ?? -1) - 240) < 1e-9)

        let fourHundred = try #require(segments.first { $0.type == .fastest400m })
        #expect(fourHundred.startDistanceMeters >= 2_000 && fourHundred.endDistanceMeters <= 3_000)
        #expect(abs((fourHundred.paceSecondsPerKilometer ?? -1) - 240) < 1e-9)

        let slowest = try #require(segments.first { $0.type == .slowest1km })
        #expect(abs((slowest.paceSecondsPerKilometer ?? -1) - 300) < 1e-9)
    }

    /// The pace divides by the distance between the two boundaries as they
    /// round, not by the nominal window length.
    @Test func testPaceUsesTheRoundedDistanceBetweenTheBoundaries() throws {
        let start = Date()
        let from = 8_388_475.4963460555
        let to = from + 1_000
        let segments = SegmentDetector.detectSegments(from: RunWorkout(routePoints: [
            segmentPoint(start: start, time: 0, distance: from, segment: 0),
            segmentPoint(start: start, time: 300, distance: to, segment: 0)
        ]))

        let fastest = try #require(segments.first { $0.type == .fastest1km })
        #expect(fastest.paceSecondsPerKilometer == (300 / (to - from)) * 1_000)
    }

    // MARK: - Edge Cases

    @Test func testSinglePointRouteReturnsNoSegments() {
        let points = [makePoint(distance: 0)]
        let workout = RunWorkout(routePoints: points)
        let segments = SegmentDetector.detectSegments(from: workout)
        #expect(segments.isEmpty, "Single point route should return no segments")
    }

    @Test func testRepeatedPointsDoNotCrash() {
        let points = (0..<20).map { i in
            RoutePoint(
                timestamp: Date(),
                latitude: 37.7749,
                longitude: -122.4194,
                altitudeMeters: 10,
                distanceFromStartMeters: 0, // All same distance
                elapsedSeconds: Double(i) * 10
            )
        }
        let workout = RunWorkout(routePoints: points)
        let segments = SegmentDetector.detectSegments(from: workout)

        // Should not crash. A route with no distance is shorter than every search window.
        #expect(segments.isEmpty)
    }

    @Test func testZeroDurationPointsDoNotCrash() {
        let points = (0..<20).map { i in
            RoutePoint(
                timestamp: Date(),
                latitude: 37.7749 + Double(i) * 0.001,
                longitude: -122.4194,
                altitudeMeters: 10 + Double(i),
                distanceFromStartMeters: Double(i) * 100,
                elapsedSeconds: 0 // All same time
            )
        }
        let workout = RunWorkout(routePoints: points)
        let segments = SegmentDetector.detectSegments(from: workout)

        // Should not crash. A window with almost no time has a pace below the valid range.
        let paceTypes: [SegmentType] = [.fastest400m, .fastest1km, .slowest1km]
        #expect(!(segments.contains { paceTypes.contains($0.type) }))
    }

    @Test func testSegmentPointRangesAreValid() {
        let workout = createWorkoutWithVaryingPace()
        let segments = SegmentDetector.detectSegments(from: workout)

        for segment in segments {
            #expect(
                segment.sourcePointRange.lowerBound < workout.routePoints.count,
                "Start index should be within bounds"
            )
            #expect(
                segment.sourcePointRange.upperBound <= workout.routePoints.count,
                "End index should be within bounds"
            )
            #expect(
                segment.sourcePointRange.lowerBound < segment.sourcePointRange.upperBound,
                "Start should be less than end"
            )
        }
    }

    // MARK: - RoutePointInterpolator index search

    @Test func testFirstIndexAtOrAfterEmptyArray() {
        let points: [RoutePoint] = []
        #expect(RoutePointInterpolator.firstIndex(atOrAfter: 100, in: points) == nil)
    }

    @Test func testFirstIndexAtOrAfterSingleElement() {
        let points = [makePoint(distance: 50)]
        #expect(RoutePointInterpolator.firstIndex(atOrAfter: 50, in: points) == 0)
        #expect(RoutePointInterpolator.firstIndex(atOrAfter: 51, in: points) == nil)
        #expect(RoutePointInterpolator.firstIndex(atOrAfter: 0, in: points) == 0)
    }

    @Test func testFirstIndexAtOrAfterExactBoundary() {
        let points = [0, 100, 200, 300, 400].map { makePoint(distance: Double($0)) }
        // Target exactly matches a point
        #expect(RoutePointInterpolator.firstIndex(atOrAfter: 200, in: points) == 2)
        // Target between points — should return next point
        #expect(RoutePointInterpolator.firstIndex(atOrAfter: 150, in: points) == 2)
        // Target before all
        #expect(RoutePointInterpolator.firstIndex(atOrAfter: -10, in: points) == 0)
        // Target beyond all
        #expect(RoutePointInterpolator.firstIndex(atOrAfter: 500, in: points) == nil)
    }

    @Test func testLastIndexAtOrBeforeEmptyArray() {
        let points: [RoutePoint] = []
        #expect(RoutePointInterpolator.lastIndex(atOrBefore: 100, in: points) == nil)
    }

    @Test func testLastIndexAtOrBeforeSingleElement() {
        let points = [makePoint(distance: 50)]
        #expect(RoutePointInterpolator.lastIndex(atOrBefore: 50, in: points) == 0)
        #expect(RoutePointInterpolator.lastIndex(atOrBefore: 49, in: points) == nil)
        #expect(RoutePointInterpolator.lastIndex(atOrBefore: 100, in: points) == 0)
    }

    @Test func testLastIndexAtOrBeforeExactBoundary() {
        let points = [0, 100, 200, 300, 400].map { makePoint(distance: Double($0)) }
        // Target exactly matches a point
        #expect(RoutePointInterpolator.lastIndex(atOrBefore: 200, in: points) == 2)
        // Target between points — should return previous point
        #expect(RoutePointInterpolator.lastIndex(atOrBefore: 250, in: points) == 2)
        // Target after all
        #expect(RoutePointInterpolator.lastIndex(atOrBefore: 500, in: points) == 4)
        // Target before all
        #expect(RoutePointInterpolator.lastIndex(atOrBefore: -10, in: points) == nil)
    }

    @Test func testLastIndexAtOrBeforeDuplicateDistanceReturnsLastMatch() {
        let points = [0, 100, 200, 200, 400].map { makePoint(distance: Double($0)) }
        #expect(RoutePointInterpolator.lastIndex(atOrBefore: 200, in: points) == 3)
    }

    // MARK: - Helpers

    private func makePoint(distance: Double) -> RoutePoint {
        RoutePoint(
            timestamp: Date(),
            latitude: 37.7749,
            longitude: -122.4194,
            altitudeMeters: nil,
            distanceFromStartMeters: distance,
            elapsedSeconds: distance / 3.0 // ~3 m/s pace
        )
    }

    private func segmentPoint(start: Date, time: Double, distance: Double, segment: Int) -> RoutePoint {
        RoutePoint(
            timestamp: start.addingTimeInterval(time),
            latitude: 1 + (distance / 100_000),
            longitude: 1,
            altitudeMeters: 10,
            distanceFromStartMeters: distance,
            elapsedSeconds: time,
            routeSegmentIndex: segment
        )
    }

    private func createWorkoutWithVaryingPace() -> RunWorkout {
        // A 3 km run with varying pace: fast, slow, then medium, 1 km each.
        var points: [RoutePoint] = []
        let startDate = Date()

        // Fast section: 4:00/km pace (240 sec/km)
        for i in 0..<20 {
            let dist = Double(i) * 50 // 50m intervals
            let time = dist * 240 / 1000
            points.append(RoutePoint(
                timestamp: startDate.addingTimeInterval(time),
                latitude: 37.7749 + dist / 111000,
                longitude: -122.4194,
                altitudeMeters: 10,
                distanceFromStartMeters: dist,
                elapsedSeconds: time
            ))
        }

        // Slow section: 6:00/km pace (360 sec/km)
        let fastEndDist = 1000.0
        let fastEndTime = fastEndDist * 240 / 1000
        for i in 1..<21 {
            let dist = fastEndDist + Double(i) * 50
            let time = fastEndTime + Double(i) * 50 * 360 / 1000
            points.append(RoutePoint(
                timestamp: startDate.addingTimeInterval(time),
                latitude: 37.7749 + dist / 111000,
                longitude: -122.4194,
                altitudeMeters: 10,
                distanceFromStartMeters: dist,
                elapsedSeconds: time
            ))
        }

        // Medium section: 5:00/km pace (300 sec/km)
        let slowEndDist = 2000.0
        let slowEndTime = fastEndTime + 1000 * 360 / 1000
        for i in 1..<21 {
            let dist = slowEndDist + Double(i) * 50
            let time = slowEndTime + Double(i) * 50 * 300 / 1000
            points.append(RoutePoint(
                timestamp: startDate.addingTimeInterval(time),
                latitude: 37.7749 + dist / 111000,
                longitude: -122.4194,
                altitudeMeters: 10,
                distanceFromStartMeters: dist,
                elapsedSeconds: time
            ))
        }

        return RunWorkout(routePoints: points)
    }

    private func createWorkoutWithElevation() -> RunWorkout {
        // Create a run with climb then descent
        var points: [RoutePoint] = []
        let startDate = Date()

        for i in 0..<50 {
            let dist = Double(i) * 100
            let time = Double(i) * 30
            let elevation: Double
            if i < 25 {
                elevation = 10 + Double(i) * 2 // Climb from 10m to 60m
            } else {
                elevation = 60 - Double(i - 25) * 2 // Descent back
            }
            points.append(RoutePoint(
                timestamp: startDate.addingTimeInterval(time),
                latitude: 37.7749 + dist / 111000,
                longitude: -122.4194,
                altitudeMeters: elevation,
                distanceFromStartMeters: dist,
                elapsedSeconds: time
            ))
        }

        return RunWorkout(routePoints: points)
    }

    // MARK: - Reliable elevation runs

    /// A missing-altitude gap separates two reliable elevation runs; it must
    /// not invalidate them, so the climb search still finds a window.
    @Test func testSeparatedReliableElevationRunsRemainValid() throws {
        let start = Date()
        let points: [RoutePoint] = (0..<10).map { index in
            let distance = Double(index) * 100
            let altitude: Double?
            switch index {
            case 0...3: altitude = 100 + Double(index) * 4
            case 4...5: altitude = nil
            default: altitude = 140 + Double(index - 6) * 5
            }
            return RoutePoint(
                timestamp: start.addingTimeInterval(distance * 0.3),
                latitude: 1 + distance / 100_000,
                longitude: 1,
                altitudeMeters: altitude,
                distanceFromStartMeters: distance,
                elapsedSeconds: distance * 0.3,
                routeSegmentIndex: 0
            )
        }
        let workout = RunWorkout(routePoints: points)
        let policy = RouteQualityPolicy(
            elevationHighlightWindowRouteFraction: 1,
            elevationHighlightMinimumWindowMeters: 200,
            elevationHighlightMaximumWindowMeters: 200,
            elevationHighlightMinimumStepMeters: 100
        )
        let context = WorkoutAnalysisContext(workout: workout, policy: policy)
        #expect(context.elevationProfile.hasMeaningfulElevation)

        let segments = try SegmentDetector.detectSegmentsAndPersonalRecords(
            from: workout, context: context, policy: policy, isCancelled: { false }
        ).segments
        #expect(segments.contains { $0.type == .biggestClimb || $0.type == .biggestDescent })
    }
}
