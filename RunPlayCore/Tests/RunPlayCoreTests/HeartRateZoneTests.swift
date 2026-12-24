import Foundation
import Testing
@testable import RunPlayCore

@Suite struct HeartRateZoneTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private var zones: HeartRateZones {
        get throws { try #require(HeartRateZones(maximumBPM: 200)) }
    }

    /// Route points at the given seconds, 3 m/s apart.
    private func route(_ points: [(seconds: Double, bpm: Double?, segment: Int)]) -> [RoutePoint] {
        points.map {
            RoutePoint(
                timestamp: start.addingTimeInterval($0.seconds),
                latitude: 1.3 + $0.seconds * 0.00002,
                longitude: 103.8,
                distanceFromStartMeters: $0.seconds * 3,
                elapsedSeconds: $0.seconds,
                heartRateBPM: $0.bpm,
                routeSegmentIndex: $0.segment
            )
        }
    }

    private func times(
        _ points: [RoutePoint], series: [HeartRateSample]? = nil, reportedSeconds: Double = 0
    ) throws -> HeartRateZoneTimes? {
        let workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Zones", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: reportedSeconds),
            heartRateSeries: series
        )
        return HeartRateZoneTimes(workout: workout, timeline: WorkoutTimeline(workout: workout), zones: try zones)
    }

    private func total(_ times: HeartRateZoneTimes) -> Double {
        times.belowZone1Seconds + times.zoneSeconds.reduce(0, +) + times.withoutReadingSeconds
    }

    // MARK: - Limits

    @Test func testDefaultLimitsAreShareOfTheMaximum() throws {
        #expect(try zones.lowerLimits == [100, 120, 140, 160, 180])
    }

    /// A limit belongs to the zone that starts there; zone 5 has no end.
    @Test(arguments: [
        (99.9, nil), (100, 0), (119.9, 0), (120, 1), (140, 2), (160, 3), (179.9, 3), (180, 4), (225, 4),
    ] as [(Double, Int?)])
    func testZoneBoundaries(bpm: Double, zone: Int?) throws {
        #expect(try zones.index(for: bpm) == zone)
    }

    @Test func testUnusableSettingsGiveNoZones() {
        #expect(HeartRateZones(maximumBPM: 99) == nil)
        #expect(HeartRateZones(maximumBPM: 231) == nil)
        #expect(HeartRateZones(maximumBPM: 190, lowerPercents: [50, 60, 60, 80, 90]) == nil)
        #expect(HeartRateZones(maximumBPM: 190, lowerPercents: [50, 60, 70, 80]) == nil)
        #expect(HeartRateZones(maximumBPM: 190, lowerPercents: [50, 60, 70, 80, 101]) == nil)
    }

    // MARK: - Times

    @Test func testRoutePointReadingsDivideTheActiveTime() throws {
        let times = try #require(try times(route([
            (0, 90, 0), (10, 90, 0), (30, 130, 0), (60, 130, 0), (100, 190, 0), (150, 190, 0),
        ])))
        #expect(times.belowZone1Seconds == 10)
        // 10–30 s has a mean of 110, 60–100 s a mean of 160.
        #expect(times.zoneSeconds == [20, 30, 0, 40, 50])
        #expect(times.withoutReadingSeconds == 0)
        #expect(total(times) == times.activeSeconds)
    }

    /// The pause from 20 s to 500 s is in no part. The missing reading at 520 s
    /// is between two valid ones 30 s apart, so that time counts.
    @Test func testAPauseAddsNoZoneTimeAndAMissingReadingEndsNoInterval() throws {
        let times = try #require(try times(route([
            (0, 130, 0), (20, 130, 0), (500, 130, 1), (520, nil, 1), (530, 130, 1), (560, 130, 1),
        ])))
        #expect(times.activeSeconds == 80)
        #expect(times.zoneSeconds == [0, 80, 0, 0, 0])
        #expect(times.withoutReadingSeconds == 0)
        #expect(total(times) == times.activeSeconds)
    }

    @Test func testTimeBeforeTheFirstAndAfterTheLastReadingHasNoReading() throws {
        let times = try #require(try times(route([
            (0, nil, 0), (10, 130, 0), (40, 130, 0), (60, nil, 0),
        ])))
        #expect(times.zoneSeconds == [0, 30, 0, 0, 0])
        #expect(times.withoutReadingSeconds == 30)
        #expect(total(times) == times.activeSeconds)
    }

    /// The series runs on through the route's pause and past its end.
    @Test func testStandaloneSeriesOnARouteCountsActiveTimeOnly() throws {
        let points = route([(0, nil, 0), (60, nil, 0), (300, nil, 1), (360, nil, 1)])
        let series = stride(from: 10.0, through: 400, by: 10).map { HeartRateSample(elapsedSeconds: $0, heartRateBPM: 150) }
        let times = try #require(try times(points, series: series))
        #expect(times.activeSeconds == 120)
        #expect(times.zoneSeconds == [0, 0, 110, 0, 0])
        #expect(times.withoutReadingSeconds == 10)
    }

    @Test func testRunWithoutARouteUsesItsReportedTime() throws {
        let series = [
            HeartRateSample(elapsedSeconds: 60, heartRateBPM: 150),
            HeartRateSample(elapsedSeconds: 120, heartRateBPM: 170),
        ] + stride(from: 150.0, through: 1_300, by: 50).map {
            HeartRateSample(elapsedSeconds: $0, heartRateBPM: 170, segmentIndex: 1)
        }
        let times = try #require(try times([], series: series, reportedSeconds: 1_200))
        #expect(times.activeSeconds == 1_200)
        // The first minute and the 30 s between the segments have no reading.
        #expect(times.zoneSeconds == [0, 0, 0, 1_110, 0])
        #expect(times.withoutReadingSeconds == 90)
    }

    /// An Apple Health series has one segment and no mark where readings stop.
    @Test func testAHoleInAStandaloneSeriesIsTimeWithoutAReading() throws {
        let seconds = Array(stride(from: 0.0, through: 600, by: 5)) + Array(stride(from: 1_200.0, through: 1_800, by: 5))
        let series = seconds.map { HeartRateSample(elapsedSeconds: $0, heartRateBPM: 130) }
        let times = try #require(try times([], series: series, reportedSeconds: 1_800))
        #expect(times.withoutReadingSeconds == 600)
        #expect(times.zoneSeconds == [0, 1_200, 0, 0, 0])
        #expect(times.belowZone1Seconds == 0)
        #expect(total(times) == times.activeSeconds)
    }

    /// A standalone series and route points follow the same limit, whether or
    /// not a point without a reading lies between.
    @Test(arguments: [(59.0, 59.0), (60, 60), (60.5, 0), (61, 0)])
    func testReadingsCountUpToAMinuteApart(gap: Double, counted: Double) throws {
        let series = [0, gap].map { HeartRateSample(elapsedSeconds: $0, heartRateBPM: 130) }
        for times in [
            try times([], series: series, reportedSeconds: 100),
            try times(route([(0, 130, 0), (gap, 130, 0), (100, nil, 0)])),
            try times(route([(0, 130, 0), (30, nil, 0), (gap, 130, 0), (100, nil, 0)])),
        ] {
            let times = try #require(times)
            #expect(times.zoneSeconds == [0, counted, 0, 0, 0])
            #expect(times.withoutReadingSeconds == 100 - counted)
        }
    }

    @Test func testRunWithoutHeartRateHasNoZoneTimes() throws {
        #expect(try times(route([(0, nil, 0), (60, nil, 0)])) == nil)
        #expect(try times([], reportedSeconds: 1_200) == nil)
    }
}
