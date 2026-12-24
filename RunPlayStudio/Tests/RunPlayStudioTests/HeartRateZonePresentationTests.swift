import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct HeartRateZonePresentationTests {

    @Test func testSettingsSurviveStorage() {
        var settings = HeartRateZoneSettings()
        #expect(settings.zones == nil, "no maximum is ever assumed")
        #expect(HeartRateZoneSettings(rawValue: settings.rawValue) == settings)

        settings.maximumBPM = 188
        settings.lowerPercents = [55, 65, 75, 85, 95]
        #expect(HeartRateZoneSettings(rawValue: settings.rawValue) == settings)
        #expect(Set((0..<20).map { _ in settings.rawValue }).count == 1, "equal settings need equal text")
        #expect(settings.zones?.lowerLimits == [103, 122, 141, 160, 179])
    }

    @Test(arguments: [
        "", "not JSON", #"{"maximumBPM":20,"lowerPercents":[50,60,70,80,90]}"#,
        #"{"maximumBPM":190,"lowerPercents":[]}"#, #"{"maximumBPM":190,"lowerPercents":[90,80,70,60,50]}"#,
    ])
    func testUnusableStoredSettingsAreRefused(_ stored: String) {
        #expect(HeartRateZoneSettings(rawValue: stored) == nil)
    }

    /// Whatever the steppers allow is a usable set of limits.
    @Test func testEveryAllowedPercentKeepsTheZonesInOrder() {
        for index in 0..<HeartRateZones.count {
            let allowed = HeartRateZoneSettings().allowedPercents(forZoneAt: index)
            for percent in [allowed.lowerBound, allowed.upperBound] {
                var settings = HeartRateZoneSettings(maximumBPM: 190)
                settings.lowerPercents[index] = percent
                #expect(settings.zones != nil, "zone \(index + 1) at \(percent)%")
            }
        }
    }

    @Test func testRowsNameEveryPartAndAddUp() throws {
        let readings = stride(from: 0.0, through: 1_200, by: 30).map { second in
            (second, second <= 300 ? 90.0 : second <= 600 ? 110 : 130)
        }
        let workout = HeartRateDisplayFixtures.workout(series: HeartRateDisplayFixtures.series(readings))
        let zones = try #require(HeartRateZones(maximumBPM: 200))
        let times = try #require(HeartRateZoneTimes(
            workout: workout, timeline: WorkoutTimeline(workout: workout), zones: zones
        ))
        let rows = HeartRateZoneRow.rows(times: times, zones: zones)

        #expect(rows.map(\.name) == [
            "Below Zone 1", "Zone 1", "Zone 2", "Zone 3", "Zone 4", "Zone 5", "No reading",
        ])
        #expect(rows.map(\.range) == [
            "under 100 bpm", "100–119 bpm", "120–139 bpm", "140–159 bpm", "160–179 bpm", "180 bpm and above", "",
        ])
        #expect(rows.map(\.seconds) == [300, 300, 600, 0, 0, 0, 300])
        #expect(rows.map(\.share).reduce(0, +) == 1)
        #expect(rows[2].timeText == "10:00")
        #expect(rows[2].shareText == "40%")
    }

    @Test func testGradeAdjustedPacesFollowTheElevation() {
        let flat = HeartRateDisplayFixtures.routePoints(count: 41).map { point in
            var point = point
            point.altitudeMeters = 10
            return point
        }
        let run = HeartRateDisplayFixtures.workout(routePoints: flat)
        let paces = GradeAdjustedPaces(workout: run, context: WorkoutAnalysisContext(workout: run))
        #expect(paces.wholeRun != nil)
        #expect(Set(paces.bySplit.keys) == Set(run.splits.map(\.id)))

        let none = HeartRateDisplayFixtures.workout(routePoints: HeartRateDisplayFixtures.routePoints(count: 41))
        #expect(GradeAdjustedPaces(workout: none, context: WorkoutAnalysisContext(workout: none))
            == GradeAdjustedPaces())
    }
}
