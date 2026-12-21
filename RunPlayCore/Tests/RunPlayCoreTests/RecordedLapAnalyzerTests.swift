import Foundation
import Testing
@testable import RunPlayCore

@Suite struct RecordedLapAnalyzerTests {

    private func makeRoute(
        pointCount: Int = 21,
        stepMeters: Double = 50,
        stepSeconds: Double = 30,
        pauseAfterIndex: Int? = nil,
        pauseSeconds: Double = 60
    ) -> [RoutePoint] {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        var elapsed: Double = 0
        var distance: Double = 0
        var segment = 0

        for i in 0..<pointCount {
            if let pauseAfterIndex, i == pauseAfterIndex + 1 {
                segment += 1
                elapsed += pauseSeconds
            }
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(elapsed),
                latitude: 37.7 + Double(i) * 0.0004,
                longitude: -122.4,
                altitudeMeters: 10 + Double(i),
                distanceFromStartMeters: distance,
                elapsedSeconds: elapsed,
                heartRateBPM: 140 + Double(i % 10),
                cadence: 80 + Double(i % 5),
                routeSegmentIndex: segment
            ))
            if i + 1 < pointCount {
                elapsed += stepSeconds
                distance += stepMeters
            }
        }
        return points
    }

    @Test func testNoPauseLap() throws {
        let points = makeRoute()
        let start = points[0].timestamp
        let provisional = RecordedLap.provisional(
            lapIndex: 1,
            source: .fit,
            trigger: .manual,
            sourceStartDate: start,
            sourceEndDate: start.addingTimeInterval(300),
            reportedMetrics: RecordedLapReportedMetrics(elapsedSeconds: 300, distanceMeters: 500)
        )
        let context = WorkoutAnalysisContext(workout: RunWorkout(routePoints: points))
        let result = try RecordedLapAnalyzer.analyze(
            provisionalLaps: [provisional],
            routePoints: points,
            context: context,
            source: .fit
        )
        #expect(result.laps.count == 1)
        let lap = result.laps[0]
        #expect(abs(lap.elapsedSeconds - 300) <= 0.5)
        #expect(abs(lap.activeSeconds - 300) <= 0.5)
        #expect(abs(lap.pausedSeconds - 0) <= 0.5)
        #expect(lap.distanceMeters > 0)
        #expect(abs(lap.elapsedSeconds - (lap.activeSeconds + lap.pausedSeconds)) <= 0.001)
        #expect(abs(lap.activeSeconds - (lap.movingSeconds + lap.stoppedSeconds)) <= 0.001)
    }

    @Test func testLapContainingRecordingPause() throws {
        let points = makeRoute(pauseAfterIndex: 5, pauseSeconds: 90)
        let start = points[0].timestamp
        let end = points.last!.timestamp
        let provisional = RecordedLap.provisional(
            lapIndex: 1,
            source: .fit,
            trigger: .distance,
            sourceStartDate: start,
            sourceEndDate: end,
            reportedMetrics: nil
        )
        let context = WorkoutAnalysisContext(workout: RunWorkout(routePoints: points))
        let result = try RecordedLapAnalyzer.analyze(
            provisionalLaps: [provisional],
            routePoints: points,
            context: context,
            source: .fit
        )
        #expect(result.laps.count == 1)
        let lap = result.laps[0]
        #expect(lap.pausedSeconds > 0)
        #expect(abs(lap.elapsedSeconds - (lap.activeSeconds + lap.pausedSeconds)) <= 0.001)
    }

    @Test func testMaterialSourceDistanceMismatch() throws {
        let points = makeRoute()
        let start = points[0].timestamp
        let provisional = RecordedLap.provisional(
            lapIndex: 1,
            source: .fit,
            trigger: .distance,
            sourceStartDate: start,
            sourceEndDate: start.addingTimeInterval(300),
            reportedMetrics: RecordedLapReportedMetrics(distanceMeters: 50_000)
        )
        let context = WorkoutAnalysisContext(workout: RunWorkout(routePoints: points))
        let result = try RecordedLapAnalyzer.analyze(
            provisionalLaps: [provisional],
            routePoints: points,
            context: context,
            source: .fit
        )
        #expect(result.diagnostics.distanceMismatchCount == 1)
        // Canonical distance is route-derived, not the absurd source value.
        #expect(result.laps[0].distanceMeters < 2_000)
    }

    @Test func testMalformedBoundariesSkipped() throws {
        let points = makeRoute()
        let provisional = RecordedLap.provisional(
            lapIndex: 1,
            source: .fit,
            trigger: .manual,
            sourceStartDate: nil,
            sourceEndDate: nil,
            reportedMetrics: nil
        )
        let context = WorkoutAnalysisContext(workout: RunWorkout(routePoints: points))
        let result = try RecordedLapAnalyzer.analyze(
            provisionalLaps: [provisional],
            routePoints: points,
            context: context,
            source: .fit
        )
        #expect(result.laps.isEmpty)
        #expect(result.diagnostics.malformedLapCount == 1)
        #expect(result.warnings.contains(.recordedLapsMalformedSkipped))
    }

    @Test func testSubCentisecondBoundaryRoundingDoesNotCountAsClamp() throws {
        let points = makeRoute()
        let start = points[0].timestamp
        let provisional = RecordedLap.provisional(
            lapIndex: 1,
            source: .fit,
            trigger: .manual,
            sourceStartDate: start.addingTimeInterval(-0.001),
            sourceEndDate: points.last!.timestamp.addingTimeInterval(0.001),
            reportedMetrics: nil
        )
        let context = WorkoutAnalysisContext(workout: RunWorkout(routePoints: points))

        let result = try RecordedLapAnalyzer.analyze(
            provisionalLaps: [provisional],
            routePoints: points,
            context: context,
            source: .fit
        )

        #expect(result.laps.count == 1)
        #expect(result.diagnostics.clampedBoundaryCount == 0)
    }

    @Test func testFirstLapStartingBeforeFirstGPSFixIsClamped() throws {
        let points = makeRoute()
        let provisional = RecordedLap.provisional(
            lapIndex: 1,
            source: .fit,
            trigger: .manual,
            sourceStartDate: points[0].timestamp.addingTimeInterval(-20),
            sourceEndDate: points.last!.timestamp,
            reportedMetrics: nil
        )
        let context = WorkoutAnalysisContext(workout: RunWorkout(routePoints: points))

        let result = try RecordedLapAnalyzer.analyze(
            provisionalLaps: [provisional],
            routePoints: points,
            context: context,
            source: .fit
        )

        #expect(result.laps.count == 1)
        #expect(abs(result.laps[0].startElapsedSeconds - 0) <= 0.001)
        #expect(result.diagnostics.clampedBoundaryCount == 1)
    }

    @Test func testCancellation() {
        let points = makeRoute(pointCount: 50)
        let start = points[0].timestamp
        let provisionals = (0..<20).map { i in
            RecordedLap.provisional(
                lapIndex: i + 1,
                source: .fit,
                trigger: .manual,
                sourceStartDate: start.addingTimeInterval(Double(i) * 30),
                sourceEndDate: start.addingTimeInterval(Double(i + 1) * 30),
                reportedMetrics: nil
            )
        }
        let context = WorkoutAnalysisContext(workout: RunWorkout(routePoints: points))
        let error = #expect(throws: (any Error).self) {
            try RecordedLapAnalyzer.analyze(
                provisionalLaps: provisionals,
                routePoints: points,
                context: context,
                source: .fit,
                cancellationCheckStride: 1,
                isCancelled: { true }
            )
        }
        if let error {
            #expect(error is CancellationError)
        }
    }

    @Test func testLargeRouteManyLapsPerformance() throws {
        // 2_001 points × 50 m ≈ 100 km; 100 synthetic laps.
        let points = makeRoute(pointCount: 2_001, stepMeters: 50, stepSeconds: 20)
        let start = points[0].timestamp
        let lapDuration = points.last!.elapsedSeconds / 100
        let provisionals = (0..<100).map { i in
            RecordedLap.provisional(
                lapIndex: i + 1,
                source: .fit,
                trigger: .distance,
                sourceStartDate: start.addingTimeInterval(Double(i) * lapDuration),
                sourceEndDate: start.addingTimeInterval(Double(i + 1) * lapDuration),
                reportedMetrics: nil
            )
        }
        let context = WorkoutAnalysisContext(workout: RunWorkout(routePoints: points))

        // Ten timed iterations, reported per iteration.
        let iterations = 10
        let elapsed = ContinuousClock().measure {
            for _ in 0..<iterations {
                do {
                    let result = try RecordedLapAnalyzer.analyze(
                        provisionalLaps: provisionals,
                        routePoints: points,
                        context: context,
                        source: .fit
                    )
                    #expect(result.laps.count == 100)
                } catch {
                    Issue.record("Unexpected error: \(error)")
                }
            }
        }
        print("RecordedLapAnalyzer 2,001 points, 100 laps: \(elapsed / iterations) per iteration")
    }

    @Test func testHundredThousandPointRouteWithThousandsOfOverlappingLaps() throws {
        let points = makeRoute(pointCount: 100_001, stepMeters: 1, stepSeconds: 1)
        let start = points[0].timestamp
        let end = points[100_000].timestamp
        let provisionals = (0..<1_000).map { index in
            RecordedLap.provisional(
                lapIndex: index + 1,
                source: .fit,
                trigger: .manual,
                sourceStartDate: start,
                sourceEndDate: end,
                reportedMetrics: nil
            )
        }
        let context = WorkoutAnalysisContext(workout: RunWorkout(routePoints: points))

        let result = try RecordedLapAnalyzer.analyze(
            provisionalLaps: provisionals,
            routePoints: points,
            context: context,
            source: .fit
        )

        #expect(result.laps.count == 1_000)
        #expect(abs((result.laps.first?.averageHeartRateBPM ?? 0) - 144.5) <= 0.01)
        #expect(result.laps.last?.maximumHeartRateBPM == 149)
        #expect(abs((result.laps.last?.averageCadence ?? 0) - 82) <= 0.01)
    }
}
