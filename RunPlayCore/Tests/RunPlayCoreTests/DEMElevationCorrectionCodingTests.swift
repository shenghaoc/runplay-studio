import Foundation
import Testing
@testable import RunPlayCore

/// `RunWorkout.recordedAltitudeSensor` and `RunWorkout.demElevationCorrection`
/// persist with the snapshot.
@Suite struct DEMElevationCorrectionCodingTests {
    private let tileSet = DEMTileSetIdentity(
        folderID: UUID(uuidString: "0F3C2A71-8E43-4C8B-9D6E-2B7A1C5D9E04")!,
        zoom: 12,
        tileSize: 256
    )

    // MARK: - Round trips

    @Test func testBarometricSensorAndCorrectionRoundTrip() throws {
        var workout = makeWorkout()
        workout.recordedAltitudeSensor = .barometric
        workout.demElevationCorrection = makeCorrection(outcome: .applied)

        let decoded = try roundTrip(workout)

        #expect(decoded.recordedAltitudeSensor == .barometric)
        #expect(decoded.demElevationCorrection == workout.demElevationCorrection)
    }

    /// The other outcomes; `.applied`
    /// round-trips in `testBarometricSensorAndCorrectionRoundTrip`.
    @Test func testEveryOutcomeRoundTrips() throws {
        let outcomes: [DEMElevationCorrection.Outcome] = [
            .noCoverage,
            .tileBudgetExceeded(minimumRequiredTileCount: 513, tileBudget: 512),
            .optedOut,
        ]
        for outcome in outcomes {
            var workout = makeWorkout()
            workout.demElevationCorrection = makeCorrection(
                outcome: outcome,
                tileSet: outcome == .optedOut ? nil : tileSet
            )
            #expect(try roundTrip(workout).demElevationCorrection == workout.demElevationCorrection, "\(outcome)")
        }
    }

    // MARK: - Coverage and staleness

    @Test func testCoverageFractionCountsOnlyCoverablePoints() throws {
        var coverage = DEMElevationCoverage()
        #expect(coverage.tileCoverageFraction == nil, "no coverable point")
        coverage.pointCount = 100
        coverage.sampledPointCount = 45
        coverage.missingTilePointCount = 4
        coverage.implausibleHeightPointCount = 1
        coverage.invalidCoordinatePointCount = 30
        coverage.outsideProjectionPointCount = 20
        #expect(coverage.coverablePointCount == 50)
        #expect(try abs(#require(coverage.tileCoverageFraction) - 0.9) <= 1e-12)

        coverage.plannedTileCount = 10
        coverage.loadedTileCount = 7
        coverage.unreadableTileCount = 1
        #expect(coverage.missingTileCount == 2)
    }

    @Test func testShouldRecorrectMatrix() {
        let otherZoom = DEMTileSetIdentity(folderID: tileSet.folderID, zoom: 14, tileSize: 256)
        let otherFolder = DEMTileSetIdentity(folderID: UUID(), zoom: 12, tileSize: 256)

        let covered = makeCorrection(outcome: .applied, missingPoints: 0, unreadableTiles: 0)
        #expect(!covered.shouldRecorrect(with: tileSet), "fully covered with the same tiles")
        #expect(covered.shouldRecorrect(with: otherFolder), "fully covered with another tile set")

        #expect(
            makeCorrection(outcome: .applied, missingPoints: 3, unreadableTiles: 0).shouldRecorrect(with: tileSet),
            "missing tiles may have been added"
        )
        #expect(
            makeCorrection(outcome: .noCoverage, missingPoints: 0, unreadableTiles: 1).shouldRecorrect(with: tileSet),
            "an unreadable tile may have been repaired"
        )

        let overBudget = makeCorrection(
            outcome: .tileBudgetExceeded(minimumRequiredTileCount: 513, tileBudget: 512),
            missingPoints: 0,
            unreadableTiles: 0
        )
        #expect(!overBudget.shouldRecorrect(with: tileSet), "the same tiles still exceed the budget")
        #expect(overBudget.shouldRecorrect(with: otherZoom), "a coarser zoom may fit")

        let optedOut = makeCorrection(outcome: .optedOut, tileSet: nil)
        #expect(!optedOut.shouldRecorrect(with: tileSet), "the user chose recorded elevation")
    }

    @Test func testListedTilesAreSortedAndCapped() {
        let keys = (0..<40).map { DEMTileKey(x: 40 - $0, y: $0 % 3) }
        let correction = DEMElevationCorrection(
            outcome: .applied,
            tileSet: tileSet,
            correctedAt: Date(timeIntervalSinceReferenceDate: 0),
            missingTiles: keys,
            unreadableTiles: keys
        )
        #expect(correction.missingTiles.count == DEMElevationCorrection.listedTileLimit)
        #expect(correction.missingTiles == Array(keys.sorted().prefix(DEMElevationCorrection.listedTileLimit)))
        #expect(correction.unreadableTiles == correction.missingTiles)
    }

    // MARK: - Helpers

    private func makeWorkout() -> RunWorkout {
        var points: [RoutePoint] = []
        for index in 0..<3 {
            let step: Double = Double(index)
            let seconds: TimeInterval = 800_000_000 + step
            let latitude: Double = 46 + step * 0.0001
            points.append(RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: seconds),
                latitude: latitude,
                longitude: 7.5,
                altitudeMeters: 1_200,
                elapsedSeconds: step
            ))
        }
        return RunWorkout(metadata: WorkoutMetadata(name: "Coding"), source: .fit, routePoints: points)
    }

    private func makeCorrection(
        outcome: DEMElevationCorrection.Outcome,
        tileSet: DEMTileSetIdentity? = nil,
        missingPoints: Int = 6,
        unreadableTiles: Int = 1
    ) -> DEMElevationCorrection {
        var coverage = DEMElevationCoverage()
        coverage.pointCount = 100
        coverage.sampledPointCount = 90
        coverage.missingTilePointCount = missingPoints
        coverage.implausibleHeightPointCount = 100 - 90 - missingPoints
        coverage.replacedRecordedPointCount = 80
        coverage.filledMissingPointCount = 10
        coverage.plannedTileCount = 9
        coverage.loadedTileCount = 9 - unreadableTiles - 1
        coverage.unreadableTileCount = unreadableTiles
        return DEMElevationCorrection(
            outcome: outcome,
            tileSet: outcome == .optedOut ? tileSet : (tileSet ?? self.tileSet),
            correctedAt: Date(timeIntervalSinceReferenceDate: 812_000_000),
            coverage: coverage,
            missingTiles: [DEMTileKey(x: 2_131, y: 1_451)],
            unreadableTiles: unreadableTiles > 0 ? [DEMTileKey(x: 2_130, y: 1_451)] : []
        )
    }

    private func roundTrip(_ workout: RunWorkout) throws -> RunWorkout {
        try Self.exportDecoder().decode(RunWorkout.self, from: Self.exportEncoder().encode(workout))
    }

    private static func exportEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func exportDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
