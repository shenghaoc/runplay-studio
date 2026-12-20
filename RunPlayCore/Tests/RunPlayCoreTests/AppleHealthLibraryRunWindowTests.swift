import Foundation
import Testing
@testable import RunPlayCore

/// The Core pieces the Apple Health import layer stands on: the library-window
/// derivation it compares against, and the import-provenance value it writes.
@Suite struct AppleHealthLibraryRunWindowTests {

    private func workout(
        start: Date?,
        end: Date? = nil,
        elapsedSeconds: Double = 0,
        routeTimestamps: [Date] = []
    ) -> RunWorkout {
        var summary = RunSummary()
        summary.totalElapsedSeconds = elapsedSeconds
        return RunWorkout(
            metadata: WorkoutMetadata(startDate: start, endDate: end),
            routePoints: routeTimestamps.map { RoutePoint(timestamp: $0, latitude: 1.3, longitude: 103.8) },
            summary: summary,
        )
    }

    private func instant(_ seconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    // MARK: - Window from a stored run

    @Test func testWindowRoundTripsWholeSecondsStartAndEnd() throws {
        let run = workout(start: instant(1_756_650_000), end: instant(1_756_653_600))
        let window = try #require(AppleHealthLibraryRunWindow(workout: WorkoutSummary(run)))
        #expect(window.startSeconds == 1_756_650_000)
        #expect(window.endSeconds == 1_756_653_600)
    }

    @Test func testWindowFallsBackToElapsedSecondsWhenEndIsMissing() throws {
        let run = workout(start: instant(1_756_650_000), end: nil, elapsedSeconds: 1_800)
        let window = try #require(AppleHealthLibraryRunWindow(workout: WorkoutSummary(run)))
        #expect(window.startSeconds == 1_756_650_000)
        #expect(window.endSeconds == 1_756_651_800)
    }

    @Test func testWindowIsNilWithoutAStart() {
        #expect(AppleHealthLibraryRunWindow(workout: WorkoutSummary(workout(start: nil, end: instant(1_756_653_600)))) == nil)
    }

    /// A run imported without a recorded start is dated by its first route
    /// point, as the library dates it everywhere else, so it still takes part in
    /// the duplicate scan.
    @Test func testWindowStartsAtTheFirstRoutePointWithoutARecordedStart() throws {
        let routed = workout(
            start: nil,
            end: instant(1_756_653_600),
            routeTimestamps: [instant(1_756_650_000), instant(1_756_651_000)]
        )
        let window = try #require(AppleHealthLibraryRunWindow(workout: WorkoutSummary(routed)))
        #expect(window.startSeconds == 1_756_650_000)
        #expect(window.endSeconds == 1_756_653_600)
    }

    /// A run whose end precedes its start cannot describe a window, and a
    /// window that ran backwards would flag unrelated runs as overlapping.
    @Test func testWindowIsNilWhenTheEndPrecedesTheStart() {
        let run = workout(start: instant(1_756_653_600), end: instant(1_756_650_000))
        #expect(AppleHealthLibraryRunWindow(workout: WorkoutSummary(run)) == nil)
    }

    @Test func testWindowIsNilWhenElapsedTimeIsUnusable() {
        #expect(
            AppleHealthLibraryRunWindow(
            workout: WorkoutSummary(workout(start: instant(1_756_650_000), end: nil, elapsedSeconds: .nan))
        ) == nil
        )
        #expect(
            AppleHealthLibraryRunWindow(
            workout: WorkoutSummary(workout(start: instant(1_756_650_000), end: nil, elapsedSeconds: -1))
        ) == nil
        )
    }

    // MARK: - Batch derivation

    @Test func testWindowsKeepInputOrderAndDropRunsThatCannotStateOne() {
        let runs = [
            workout(start: instant(1_700_000_000), end: instant(1_700_000_600)),
            workout(start: nil, end: instant(1_700_000_600)),
            workout(start: instant(1_700_001_000), end: instant(1_700_001_600)),
        ]

        let windows = AppleHealthLibraryRunWindow.windows(for: runs.summaries)

        #expect(windows.count == 2)
        #expect(windows.map(\.startSeconds) == [1_700_000_000, 1_700_001_000])
    }

    // MARK: - Import provenance

    @Test func testAppleHealthImportProviderRoundTripsThroughCodable() throws {
        let provenance = WorkoutImportProvenance(
            provider: .appleHealthExport,
            providerActivityID: "1756650000-1756653600-HKWorkoutActivityTypeRunning-0",
            contentSHA256: "abc123",
            originalFilename: "route_1.gpx"
        )

        let data = try JSONEncoder().encode(provenance)
        let decoded = try JSONDecoder().decode(WorkoutImportProvenance.self, from: data)

        #expect(decoded == provenance)
        // The persisted raw value is stable: snapshots written today must decode
        // as themselves after any future case is added to the enum.
        #expect(WorkoutImportProvider.appleHealthExport.rawValue == "appleHealthExport")
    }

    /// An existing snapshot's raw value must keep decoding, because adding this
    /// case must not invalidate libraries written before it existed.
    @Test func testPreExistingProviderRawValuesStillDecode() throws {
        for raw in ["singleFile", "stravaBulkExport", "fitMultiSessionFile", "unknown"] {
            let json = Data(#"{"provider":"\#(raw)"}"#.utf8)
            let decoded = try JSONDecoder().decode(WorkoutImportProvenance.self, from: json)
            #expect(decoded.provider.rawValue == raw)
            #expect(decoded.provider != .appleHealthExport)
        }
    }

    @Test func testAppleHealthImportIsSearchableByItsProvider() {
        let provenance = WorkoutImportProvenance(
            provider: .appleHealthExport,
            providerActivityID: "1756650000-1756653600-HKWorkoutActivityTypeRunning-0",
            originalFilename: "route_1.gpx"
        )
        let run = RunWorkout(
            metadata: WorkoutMetadata(startDate: instant(1_756_650_000)),
            source: .healthKit,
            importProvenance: provenance
        )
        let entry = WorkoutLibraryEntry.make(from: WorkoutSummary(run), manifestIndex: 0, isFavorite: false)
        #expect(entry.importProvider == .appleHealthExport)

        let document = WorkoutLibrarySearchDocument.make(from: entry)

        #expect(
            document.normalizedText.contains("apple health"),
            "a user searching for the source should find it, got: \(document.normalizedText)"
        )
        #expect(document.normalizedText.contains("applehealthexport"))
    }
}
