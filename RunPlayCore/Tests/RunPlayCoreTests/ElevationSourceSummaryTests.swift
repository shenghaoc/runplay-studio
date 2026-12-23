import Foundation
import Testing
@testable import RunPlayCore

/// The words the elevation chart, its source note, the import summary,
/// VoiceOver, and the JSON export use for a workout's elevation source.
@Suite struct ElevationSourceSummaryTests {
    private let tileSet = DEMTileSetIdentity(folderID: UUID(), zoom: 13, tileSize: 256)

    private static let labelCases: [
        (source: ElevationSourceSummary.Source, sensor: RecordedAltitudeSensor, label: String)
    ] = [
        (.none, .unknown, "No elevation data"),
        (.recorded, .barometric, "Barometric altimeter"),
        (.recorded, .unknown, "Recorded altitude (sensor unknown)"),
        (.dem, .unknown, "DEM tiles"),
        (.demAndRecorded, .barometric, "Barometric altimeter and DEM tiles"),
        (.demAndRecorded, .unknown, "DEM tiles and recorded altitude"),
    ]

    // One case per label. Only `.recorded` and `.demAndRecorded` read the
    // sensor, so each has a case per sensor.
    @Test(arguments: ElevationSourceSummaryTests.labelCases)
    func testLabelsNameEverySourceAndSensor(
        source: ElevationSourceSummary.Source,
        sensor: RecordedAltitudeSensor,
        label: String
    ) {
        let summary = ElevationSourceSummary(source: source, recordedAltitudeSensor: sensor, correction: nil)
        #expect(summary.label == label, "\(source), \(sensor)")
        #expect(summary.notes.isEmpty, "never corrected: nothing to add")
    }

    private static let sourceCases: [(name: String, dem: Int, recorded: Int, source: ElevationSourceSummary.Source)] = [
        ("no DEM, no recorded", 0, 0, .none),
        ("recorded only", 0, 5, .recorded),
        ("DEM only", 5, 0, .dem),
        ("DEM and recorded", 3, 2, .demAndRecorded),
    ]

    // One decision reads both counts, so every pair of zero and non-zero.
    @Test(arguments: ElevationSourceSummaryTests.sourceCases)
    func testSourceFollowsTheProfileCounts(name: String, dem: Int, recorded: Int, source: ElevationSourceSummary.Source) throws {
        let workout = RunWorkout(routePoints: [])
        let counts = ElevationSourceCounts(demPointCount: dem, recordedPointCount: recorded)
        #expect(ElevationSourceSummary(workout: workout, sourceCounts: counts).source == source, Comment(rawValue: name))
    }

    /// Decision 5: a barometric GPX or TCX overridden by DEM must be visible.
    @Test func testReplacingAltitudeFromAnUnstatedSensorSaysSoPlainly() {
        var coverage = DEMElevationCoverage()
        coverage.pointCount = 1_000
        coverage.sampledPointCount = 1_000
        coverage.replacedRecordedPointCount = 1_000
        let summary = summary(.dem, .unknown, outcome: .applied, coverage: coverage)

        #expect(
            summary.notes == [
            "DEM tiles replaced the recorded altitude at 100% of points. This file does not say which "
                + "sensor recorded that altitude; if it was a barometric altimeter, choose Use Recorded "
                + "Elevation to keep it."
        ]
        )
        #expect(
            summary.spokenSummary == "Elevation source: DEM tiles. " + summary.notes[0]
        )
    }

    @Test func testBarometricGapFillAndPartialCoverageNotes() {
        var coverage = DEMElevationCoverage()
        coverage.pointCount = 1_000
        coverage.sampledPointCount = 996
        coverage.missingTilePointCount = 4
        coverage.keptBarometricPointCount = 995
        coverage.filledMissingPointCount = 1
        coverage.plannedTileCount = 5
        coverage.loadedTileCount = 3
        coverage.unreadableTileCount = 1

        // The singular forms are the String Catalog's English plural variants.
        let expected = [
            "The recorded barometric altitude is kept wherever it exists.",
            "DEM tiles filled 1 point that had no recorded altitude.",
            "DEM tiles covered 99% of the route; 1 tile is missing from the folder.",
            "1 tile could not be read.",
        ]
        #expect(
            summary(.demAndRecorded, .barometric, outcome: .applied, coverage: coverage).notes == expected
        )
    }

    @Test func testOutcomesWithoutDEMExplainThemselves() {
        #expect(
            summary(.recorded, .unknown, outcome: .noCoverage).notes == [
            "Not corrected: no DEM tile in the folder covers this route."
        ]
        )
        #expect(
            summary(.recorded, .unknown, outcome: .optedOut).notes == [
            "DEM correction is off for this workout because Use Recorded Elevation is chosen."
        ]
        )
        #expect(
            summary(.recorded, .unknown, outcome: .tileBudgetExceeded(minimumRequiredTileCount: 300, tileBudget: 256)).notes == ["Not corrected: this route needs at least 300 DEM tiles, more than the 256 one correction may read. "
                + "Tiles at a lower zoom cover more ground each."]
        )
    }

    @Test func testPercentagesNeverOverstateCoverage() {
        #expect(ElevationSourceSummary.percent(1) == "100%", "the whole")
        #expect(ElevationSourceSummary.percent(0.999) == "99%", "just below the whole rounds down")
        #expect(ElevationSourceSummary.percent(0.004) == "less than 1%", "above zero, below one percent")
        #expect(ElevationSourceSummary.percent(0) == "0%", "zero")
        #expect(ElevationSourceSummary.percent(.nan) == "0%", "not a number")
        #expect(ElevationSourceSummary.percent(3, of: 0) == "0%", "zero denominator")
    }

    @Test func testImportSummaries() {
        var coverage = DEMElevationCoverage()
        coverage.pointCount = 100
        coverage.sampledPointCount = 92
        coverage.missingTilePointCount = 8
        coverage.replacedRecordedPointCount = 92
        let replaced = record(.applied, coverage: coverage)
        #expect(
            replaced.importSummary(recordedAltitudeSensor: .unknown) == "Elevation corrected from DEM tiles covering 92% of the route, replacing recorded altitude from an unstated sensor."
        )

        coverage.replacedRecordedPointCount = 0
        coverage.filledMissingPointCount = 92
        #expect(
            record(.applied, coverage: coverage).importSummary(recordedAltitudeSensor: .unknown) == "Elevation corrected from DEM tiles covering 92% of the route."
        )

        coverage.filledMissingPointCount = 2
        coverage.keptBarometricPointCount = 90
        #expect(
            record(.applied, coverage: coverage).importSummary(recordedAltitudeSensor: .barometric) == "Barometric elevation kept; DEM tiles filled 2 points without it."
        )
        #expect(
            record(.noCoverage).importSummary(recordedAltitudeSensor: .unknown) == "Elevation not corrected: no DEM tile covers this route."
        )
    }

    @Test func testBatchImportSummaryTotalsOutcomes() {
        #expect(DEMElevationCorrection.batchImportSummary([]) == nil)
        #expect(
            DEMElevationCorrection.batchImportSummary([
                record(.applied), record(.applied), record(.noCoverage),
                record(.tileBudgetExceeded(minimumRequiredTileCount: 9, tileBudget: 4)), nil,
            ]) == "DEM elevation for 5 runs: 2 corrected, 1 outside the tiles, "
                + "1 needing more tiles than one correction may read, 1 not corrected after an error."
        )
    }

    @Test func testExportNamesTheSourceWithoutTheFolder() throws {
        var workout = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        try DEMElevationCorrector().correct(&workout, using: SyntheticDEMTiles(height: 250))

        let data = try JSONEncoder().encode(WorkoutExportSummary(workout: workout, segments: []))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["exportVersion"] == nil)
        let source = try #require(object["elevationSource"] as? [String: Any])
        #expect((source["source"] as? String) == "dem")
        #expect((source["recordedAltitudeSensor"] as? String) == "unknown")
        #expect((source["demPointCount"] as? Int) == workout.routePoints.count)
        let correction = try #require(source["demCorrection"] as? [String: Any])
        #expect((correction["outcome"] as? String) == "applied")
        #expect((correction["zoom"] as? Int) == SyntheticDEMTiles.zoom)
        #expect((correction["tileCoverageFraction"] as? Double) == 1)
        #expect(correction["folderID"] == nil, "the export never identifies the tile folder")
    }

    // MARK: - Helpers

    private func record(
        _ outcome: DEMElevationCorrection.Outcome,
        coverage: DEMElevationCoverage = DEMElevationCoverage()
    ) -> DEMElevationCorrection {
        DEMElevationCorrection(
            outcome: outcome,
            tileSet: outcome == .optedOut ? nil : tileSet,
            correctedAt: Date(timeIntervalSinceReferenceDate: 0),
            coverage: coverage
        )
    }

    private func summary(
        _ source: ElevationSourceSummary.Source,
        _ sensor: RecordedAltitudeSensor,
        outcome: DEMElevationCorrection.Outcome,
        coverage: DEMElevationCoverage = DEMElevationCoverage()
    ) -> ElevationSourceSummary {
        ElevationSourceSummary(source: source, recordedAltitudeSensor: sensor, correction: record(outcome, coverage: coverage))
    }
}
