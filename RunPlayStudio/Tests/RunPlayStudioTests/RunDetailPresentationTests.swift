import Foundation
import Testing
import RunPlayCore
@testable import RunPlayStudio

/// What the run detail says about a run that has no GPS route: where its
/// distance came from, why it has no splits, and what it still offers.
@Suite struct RunDetailPresentationTests {
    private typealias Fixtures = HeartRateDisplayFixtures

    // MARK: - Distance provenance

    @Test func testRouteLessHealthRunLabelsItsDistanceAsAppleHealths() {
        let workout = Fixtures.workout(source: .healthKit)

        #expect(workout.summary.distanceProvenance == .sourceReported)
        #expect(
            DistanceProvenancePresentation.label(for: workout) == "Distance from Apple Health (no GPS route)"
        )
    }

    @Test func testGPSDerivedDistanceNeedsNoLabel() {
        let routed = Fixtures.workout(
            source: .healthKit,
            routePoints: Fixtures.routePoints(count: 4),
            series: Fixtures.series([(0, 120), (60, 130)])
        )

        #expect(routed.summary.distanceProvenance == .gpsDerived)
        #expect(
            DistanceProvenancePresentation.label(for: routed) == nil,
            "a routed Health run's distance is measured along its route"
        )
        #expect(DistanceProvenancePresentation.label(for: Fixtures.workout(
            source: .fit,
            routePoints: Fixtures.routePoints(count: 4)
        )) == nil)
    }

    @Test func testASourceReportedDistanceFromAnotherSourceIsStillLabelled() throws {
        var workout = Fixtures.workout(source: .healthKit)
        workout.source = .strava

        let label = try #require(DistanceProvenancePresentation.label(for: workout))

        #expect(label == "Distance reported by the source (no GPS route)")
        #expect(!label.contains("Apple Health"), "a label never names a source the run did not come from")
    }

    @Test func testDistanceHelpOnlyClaimsARouteWhenThereIsOne() {
        #expect(
            DistanceProvenancePresentation.distanceHelp(for: Fixtures.workout(
                source: .fit,
                routePoints: Fixtures.routePoints(count: 4)
            )) == "Total recorded route distance."
        )

        let help = DistanceProvenancePresentation.distanceHelp(for: Fixtures.workout(source: .healthKit))
        #expect(help.contains("Apple Health"), Comment(rawValue: help))
        #expect(help.contains("did not measure"), Comment(rawValue: help))
        #expect(!help.contains("route distance"), Comment(rawValue: help))
    }

    /// A run imported with a duration and no distance is source-reported for
    /// its time alone. Its zero is not a distance Apple Health reported, so
    /// neither the label nor the help says one was.
    @Test func testADurationOnlyRunIsNotSaidToHaveAReportedDistance() throws {
        var workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Treadmill", startDate: Fixtures.start),
            source: .healthKit,
            summary: RunSummary(totalDistanceMeters: 0, totalElapsedSeconds: 1_800),
        )
        WorkoutAnalyzer().analyze(&workout)
        #expect(workout.summary.distanceProvenance == .sourceReported)

        #expect(
            DistanceProvenancePresentation.label(for: workout) == "No distance from Apple Health (no GPS route)"
        )
        let help = DistanceProvenancePresentation.distanceHelp(for: workout)
        #expect(help == "Apple Health reported no distance for this run, and it has no GPS route to measure one.")

        workout.source = .strava
        #expect(
            DistanceProvenancePresentation.label(for: workout) == "No distance reported by the source (no GPS route)"
        )
    }

    // MARK: - Splits

    @Test func testSplitsSaySoPlainlyWhenThereIsNoRoute() {
        #expect(SplitsPresentation.needsRouteMessage.contains("GPS route"))
        #expect(SplitsPresentation.distanceSplitsContent(hasRoute: false) == .needsRoute)
        #expect(SplitsPresentation.distanceSplitsContent(hasRoute: true) == .table)
    }

    @Test func testNoSplitsMessageEverPromisesSplitsAreAvailable() {
        #expect(!SplitsPresentation.needsRouteMessage.contains("still available"))
        // Without a route the table is not shown, so the line that promises
        // calculated splits must not be either.
        #expect(SplitsPresentation.noRecordedLapsNotice(hasRoute: false, hasRecordedLaps: false) == nil)
        #expect(SplitsPresentation.noRecordedLapsNotice(hasRoute: false, hasRecordedLaps: true) == nil)
    }

    @Test func testARoutedRunWithoutLapsKeepsItsExistingNotice() {
        #expect(
            SplitsPresentation.noRecordedLapsNotice(hasRoute: true, hasRecordedLaps: false) == "No recorded laps in this file. Calculated distance splits are still available."
        )
        #expect(SplitsPresentation.noRecordedLapsNotice(hasRoute: true, hasRecordedLaps: true) == nil)
    }

    // MARK: - The route-less notice

    @Test func testRouteLessNoticeOffersHeartRateOnlyWhenTheRunHasIt() {
        let withHeartRate = RouteLessNoticePresentation.message(hasHeartRate: true)
        let without = RouteLessNoticePresentation.message(hasHeartRate: false)

        #expect(withHeartRate.contains("heart rate and summary metrics"), Comment(rawValue: withHeartRate))
        #expect(!without.localizedCaseInsensitiveContains("heart rate"), Comment(rawValue: without))
        #expect(without.contains("only summary metrics"), Comment(rawValue: without))

        // Cadence rides on route points, so a run with none cannot have it.
        for message in [withHeartRate, without] {
            #expect(!message.localizedCaseInsensitiveContains("cadence"), Comment(rawValue: message))
            #expect(message.contains("No GPS route"), Comment(rawValue: message))
            #expect(message.contains("splits"), Comment(rawValue: message))
        }
    }

    @Test func testTheOverviewSaysSoInsteadOfShowingABlankMap() {
        #expect(RouteLessNoticePresentation.mapTitle == "No GPS route")

        let withHeartRate = RouteLessNoticePresentation.mapDetail(hasHeartRate: true)
        let without = RouteLessNoticePresentation.mapDetail(hasHeartRate: false)

        #expect(withHeartRate.contains("no map or replay"), Comment(rawValue: withHeartRate))
        #expect(withHeartRate.contains("heart rate is on the Charts tab"), Comment(rawValue: withHeartRate))
        #expect(without.contains("no map or replay"), Comment(rawValue: without))
        #expect(
            !without.localizedCaseInsensitiveContains("heart rate"),
            "a run with no heart rate is never pointed at a chart that has none"
        )
    }

    // MARK: - Analyzed runs, with and without heart rate

    @Test func testRoutedRunWhoseHeartRateIsASeriesShowsAnAverageAndMax() throws {
        let workout = Fixtures.workout(
            routePoints: Fixtures.routePoints(count: 6),
            series: Fixtures.series([(0, 118), (60, 130), (120, 142)])
        )

        #expect(try abs(#require(AverageHeartRateDisplay.value(for: workout.summary)) - 130) <= 1e-9)
        #expect(workout.summary.maxHeartRateBPM == 142)
    }

    @Test(arguments: [false, true])
    func testRunsWithoutHeartRateShowNoAverageRatherThanZero(hasRoutePoints: Bool) {
        let workout = hasRoutePoints
            ? Fixtures.workout(routePoints: Fixtures.routePoints(count: 4))
            : Fixtures.workout()
        #expect(workout.summary.averageHeartRateBPM == nil)
        #expect(workout.summary.maxHeartRateBPM == nil)
        #expect(AverageHeartRateDisplay.value(for: workout.summary) == nil)
    }
}

@Suite struct RunDetailPresentationCaseTests {
    enum AverageCase: Sendable, CaseIterable, CustomTestStringConvertible {
        case summaryHasAverage
        case summaryHasNoAverage

        var testDescription: String {
            switch self {
            case .summaryHasAverage: "testAverageHeartRateShowsWhenTheSummaryHasOne"
            case .summaryHasNoAverage: "testNothingShowsWhenTheSummaryHasNoAverage"
            }
        }
    }

    // Average heart rate in the header, the sidebar and the charts.
    @Test(arguments: AverageCase.allCases)
    func averageHeartRateDisplayValue(_ averageCase: AverageCase) {
        switch averageCase {
        case .summaryHasAverage:
            var summary = RunSummary()
            summary.averageHeartRateBPM = 142.5
            #expect(AverageHeartRateDisplay.value(for: summary) == 142.5)
        case .summaryHasNoAverage:
            #expect(AverageHeartRateDisplay.value(for: RunSummary()) == nil)

            for notAnAverage in [0, -1, .nan, .infinity] as [Double] {
                var summary = RunSummary()
                summary.averageHeartRateBPM = notAnAverage
                #expect(
                    AverageHeartRateDisplay.value(for: summary) == nil,
                    "\(notAnAverage) is not an average heart rate"
                )
            }
        }
    }
}
