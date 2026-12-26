import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// The Apple Health review sheet: its derivations, its selection rules, and the
/// lifecycle it shares with the other batch sheets.
///
/// The scan and the archive read are `RunPlayCore`'s to prove. Proven here
/// is everything above them: what a row says, which rows start checked, what the
/// report claims afterwards, and that a pass which does not commit leaves the
/// library exactly as it was.
@Suite final class AppleHealthReviewTests {

    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppleHealthReviewTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Fixtures

    private static let running = "HKWorkoutActivityTypeRunning"

    private func candidate(
        index: Int,
        start: Int64,
        end: Int64,
        activity: String = running,
        route: String? = nil,
        heartRateBeats: [Double] = [],
        distanceMeters: Double? = 5_000,
        status: AppleHealthCandidateStatus = .ready,
        origin: AppleHealthDuplicateOrigin? = nil,
        utcOffsetSeconds: Int = 0
    ) -> AppleHealthWorkoutCandidate {
        let statistics = distanceMeters.map { meters in
            [AppleHealthWorkoutStatistic(
                type: "HKQuantityTypeIdentifierDistanceWalkingRunning",
                unit: "km",
                sum: meters / 1_000
            )]
        } ?? []
        let heartRate = heartRateBeats.enumerated().map { offset, beats in
            AppleHealthHeartRateReading(
                startSeconds: start + Int64(offset) * 60,
                durationSeconds: 0,
                beatsPerMinute: beats
            )
        }
        return AppleHealthWorkoutCandidate(
            id: "\(start)-\(end)-\(activity)-\(index)",
            sourceIndex: index,
            window: AppleHealthWorkoutWindow(
                startSeconds: start,
                endSeconds: end,
                activityType: activity,
                utcOffsetSeconds: utcOffsetSeconds
            ),
            statistics: statistics,
            routeArchivePath: route,
            heartRate: heartRate,
            sourceDistanceMeters: distanceMeters,
            status: status,
            duplicateOrigin: origin
        )
    }

    private func scanResult(
        candidates: [AppleHealthWorkoutCandidate],
        dropped: Int = 0,
        unmatchedRoutes: Int = 0,
        excluded: [String: Int] = [:]
    ) -> AppleHealthArchiveScanResult {
        AppleHealthArchiveScanResult(
            scan: AppleHealthExportScan(
                workouts: candidates.map {
                    AppleHealthExportScan.WorkoutEntry(
                        window: $0.window,
                        statistics: $0.statistics,
                        routeArchivePath: $0.routeArchivePath,
                        heartRate: $0.heartRate
                    )
                },
                droppedWorkoutCount: dropped
            ),
            candidates: candidates,
            exportXMLEntryPath: "apple_health_export/export.xml",
            usedCaseInsensitiveXMLLookup: false,
            report: AppleHealthArchiveReport(
                workoutCount: candidates.count,
                candidateCount: candidates.count,
                duplicateCandidateCount: candidates.count { $0.status != .ready },
                droppedWorkoutCount: dropped,
                unmatchedRouteReferenceCount: unmatchedRoutes,
                routeEntryCount: 0,
                entryCount: 1,
                uncompressedXMLBytes: 0,
                excludedWorkoutsByActivityType: excluded
            )
        )
    }

    private func makeSession(_ candidates: [AppleHealthWorkoutCandidate]) -> AppleHealthImportSession {
        AppleHealthImportSession(
            archiveURL: tempDir.appendingPathComponent("export.zip"),
            scanResult: scanResult(candidates: candidates),
            securityScoped: false
        )
    }

    private func makeAppState(
        announcer: any AccessibilityAnnouncing = RecordingAccessibilityAnnouncer()
    ) -> AppState {
        AppState(
            storeActor: WorkoutLibraryStoreActor(
                store: SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
            ),
            importService: WorkoutImportService(),
            appleHealthArchiveService: AppleHealthArchiveService(),
            accessibilityAnnouncer: announcer
        )
    }

    private func present(_ appState: AppState, _ result: AppleHealthArchiveScanResult) {
        appState.imports.presentAppleHealthReview(
            result,
            archiveURL: tempDir.appendingPathComponent("export.zip"),
            securityScoped: false
        )
    }

    /// A zipped `apple_health_export` folder whose export.xml is `document`.
    ///
    /// Foundation's upload coordination does the zipping, so the test needs no
    /// archive library of its own.
    private func exportArchive(_ document: String) throws -> URL {
        let folder = tempDir.appendingPathComponent("apple_health_export", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(document.utf8).write(to: folder.appendingPathComponent("export.xml"))
        let destination = tempDir.appendingPathComponent("export.zip")
        var copyError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) {
            do { try FileManager.default.copyItem(at: $0, to: destination) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError { throw error }
        return destination
    }

    /// An app whose Health reader extracts into this test's directory. When
    /// asked, its free-space probe, which runs just before the document is
    /// extracted, cancels the scan's task as a Cancel pressed then would.
    private func makeAppState(cancellingAtExtraction: Bool) -> AppState {
        AppState(
            storeActor: WorkoutLibraryStoreActor(
                store: SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
            ),
            importService: WorkoutImportService(),
            appleHealthArchiveService: AppleHealthArchiveService(
                policy: .default,
                extractionRoot: tempDir.appendingPathComponent("extractions"),
                staleExtractionAge: 3_600,
                availableCapacity: { _ in
                    if cancellingAtExtraction { withUnsafeCurrentTask { $0?.cancel() } }
                    return nil
                }
            ),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
    }

    /// One running workout over the given window, as an export document.
    private func healthDocument(runningFrom start: Int64, to end: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        func stamp(_ seconds: Int64) -> String {
            formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <HealthData locale="en_US">
        <Workout workoutActivityType="HKWorkoutActivityTypeRunning" startDate="\(stamp(start))" endDate="\(stamp(end))"/>
        </HealthData>
        """
    }

    /// Await the import task instead of polling the sheet's phase.
    private func waitForTerminalPhase(_ appState: AppState) async {
        await appState.imports.appleHealthTask?.value
    }

    // MARK: - Row wording

    @Test(arguments: [
        (raw: "HKWorkoutActivityTypeRunning", readable: "Running"),
        (raw: "HKWorkoutActivityTypeHighIntensityIntervalTraining", readable: "High Intensity Interval Training"),
        (raw: "Cycling", readable: "Cycling"),
        (raw: "", readable: "Workout"),
    ])
    func testActivityNamesAreReadableAndAnUnknownShapeIsLeftAlone(raw: String, readable: String) {
        #expect(AppleHealthReviewPresentation.activityName(raw) == readable, Comment(rawValue: raw))
    }

    @Test(arguments: [(span: Int64(2_645), text: "44m 5s"), (span: Int64(-5), text: "0m 0s")])
    func testDurationComesFromTheWindowInHoursAndMinutes(span: Int64, text: String) {
        let window = AppleHealthWorkoutWindow(
            startSeconds: 0, endSeconds: span, activityType: Self.running, utcOffsetSeconds: 0
        )
        #expect(
            AppleHealthReviewPresentation.durationText(window, locale: Locale(identifier: "en_US")) == text
        )
    }

    /// A row's date is the clock time where the workout was recorded, not where
    /// this Mac is: one instant recorded at two offsets shows two clock times.
    @Test func testDateIsShownInTheOffsetTheWorkoutWasRecordedAt() throws {
        let instant: Int64 = 1_756_659_600
        let east = AppleHealthReviewPresentation.dateText(startSeconds: instant, utcOffsetSeconds: 28_800)
        let west = AppleHealthReviewPresentation.dateText(startSeconds: instant, utcOffsetSeconds: -18_000)

        let eastZone = try #require(TimeZone(secondsFromGMT: 28_800))
        let eastClock = Date(timeIntervalSince1970: TimeInterval(instant))
            .formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: eastZone))
        #expect(east == eastClock + " (UTC+08:00)")
        #expect(west.hasSuffix(" (UTC−05:00)"))
        #expect(east.dropLast(12) != west.dropLast(12))

        // The report names the run by the same time as the review.
        let item = AppleHealthImportItemResult(
            candidateID: "a", activityType: Self.running,
            startSeconds: instant, utcOffsetSeconds: 28_800, outcome: .imported
        )
        #expect(AppleHealthReviewPresentation.itemTitle(item).hasSuffix(east))
    }

    @Test func testDistanceIsKilometresAndADashMeansNoNumber() {
        #expect(
            AppleHealthReviewPresentation.distanceText(
            candidate(index: 0, start: 0, end: 60, distanceMeters: 5_000)) == "5.00 km"
        )
        #expect(
            AppleHealthReviewPresentation.distanceText(
            candidate(index: 0, start: 0, end: 60, distanceMeters: nil)) == "—"
        )
        #expect(
            AppleHealthReviewPresentation.distanceText(
            candidate(index: 0, start: 0, end: 60, distanceMeters: 0)) == "—"
        )
    }

    @Test func testDistanceHelpSaysWhereTheNumberComesFrom() {
        // A routed row's figure is the export's; only its dash stands for the
        // distance the route will give.
        let routed = candidate(index: 0, start: 0, end: 60, route: "apple_health_export/workout-routes/a.gpx")
        #expect(routed.distanceProvenance == .gpsDerived)
        #expect(
            AppleHealthReviewPresentation.distanceHelp(routed) == "Reported by the export. The imported run's distance is measured from its route."
        )
        let routedWithoutFigure = candidate(
            index: 0, start: 0, end: 60, route: "apple_health_export/workout-routes/a.gpx", distanceMeters: nil
        )
        #expect(
            AppleHealthReviewPresentation.distanceHelp(routedWithoutFigure) == "Measured from this workout's route when it is imported"
        )

        let routeLess = candidate(index: 0, start: 0, end: 60, route: nil)
        #expect(routeLess.distanceProvenance == .sourceReported)
        #expect(
            AppleHealthReviewPresentation.distanceHelp(routeLess) == "Reported by the export itself"
        )
        // A route-less row's dash is a distance the export never gave.
        let withoutDistance = candidate(index: 0, start: 0, end: 60, route: nil, distanceMeters: nil)
        #expect(
            AppleHealthReviewPresentation.distanceHelp(withoutDistance) == "The export reports no distance for this workout"
        )
    }

    @Test func testRouteAndHeartRateIndicatorsFollowTheCandidate() {
        let withBoth = candidate(
            index: 0, start: 0, end: 60,
            route: "apple_health_export/workout-routes/a.gpx",
            heartRateBeats: [140]
        )
        #expect(AppleHealthReviewPresentation.hasRoute(withBoth))
        #expect(AppleHealthReviewPresentation.hasHeartRate(withBoth))
        #expect(AppleHealthReviewPresentation.routeAccessibilityLabel(withBoth) == "Has a route")

        let withNeither = candidate(index: 0, start: 0, end: 60, route: nil, heartRateBeats: [])
        #expect(!AppleHealthReviewPresentation.hasRoute(withNeither))
        #expect(!AppleHealthReviewPresentation.hasHeartRate(withNeither))
        #expect(AppleHealthReviewPresentation.heartRateAccessibilityLabel(withNeither) == "No heart rate")
    }

    /// A row whose named route file the export lacks says so, in its Route
    /// column and its label, rather than claiming a route or a plain "No route".
    @Test func testARowNamingAMissingRouteFileSaysTheExportDoesNotContainIt() {
        var missing = candidate(index: 0, start: 0, end: 60,
                                route: "apple_health_export/workout-routes/absent.gpx")
        missing.isRouteFileMissing = true
        #expect(!AppleHealthReviewPresentation.hasRoute(missing))
        #expect(AppleHealthReviewPresentation.routeIndicator(missing) == .missingFile)
        #expect(
            AppleHealthReviewPresentation.routeAccessibilityLabel(missing) == "Names a route file the export doesn't contain"
        )
        #expect(
            AppleHealthReviewPresentation.rowAccessibilityLabel(missing)
            .contains("; Names a route file the export doesn't contain; No heart rate;")
        )
        // It imports without a route, so its distance is the export's.
        #expect(AppleHealthReviewPresentation.distanceHelp(missing) == "Reported by the export itself")

        let present = candidate(index: 1, start: 100, end: 160,
                                route: "apple_health_export/workout-routes/present.gpx")
        #expect(AppleHealthReviewPresentation.routeIndicator(present) == .present)
        #expect(AppleHealthReviewPresentation.routeAccessibilityLabel(present) == "Has a route")

        let none = candidate(index: 2, start: 200, end: 260, route: nil)
        #expect(AppleHealthReviewPresentation.routeIndicator(none) == .absent)
        #expect(AppleHealthReviewPresentation.routeAccessibilityLabel(none) == "No route")
    }

    @Test func testRowAccessibilityLabelIncludesTheEntireFlagReasonAndProvenance() {
        let row = candidate(index: 0, start: 0, end: 60,
                            heartRateBeats: [140], status: .possibleDuplicate, origin: .withinExport)
        let reason = AppleHealthReviewPresentation.flagText(row)!
        let label = AppleHealthReviewPresentation.rowAccessibilityLabel(row)
        #expect(label.contains(reason))
        #expect(label.contains("Running"))
        #expect(label.contains("Duration 1m 0s"))
        #expect(label.contains("Distance 5.00 km, Reported by the export itself"))
        #expect(label.contains("No route; Has heart rate"))
    }

    @Test func testEveryFlagStatesWhatItIsAndWhatItMatched() {
        #expect(
            AppleHealthReviewPresentation.flagText(candidate(
                index: 0, start: 0, end: 60, status: .duplicate, origin: .withinExport)) == "Duplicate — Overlaps another workout in this export"
        )
        #expect(
            AppleHealthReviewPresentation.flagText(candidate(
                index: 1, start: 100, end: 200, status: .possibleDuplicate, origin: .existingLibrary)) == "Possible duplicate — Overlaps a run already in your library"
        )
        #expect(AppleHealthReviewPresentation.flagText(candidate(index: 2, start: 300, end: 400)) == nil)
    }

    @Test(arguments: [(offset: 0, text: " (UTC)"), (offset: 19_800, text: " (UTC+05:30)")])
    func testTheRecordedOffsetIsShownAlsoWhenItIsZero(offset: Int, text: String) {
        #expect(AppleHealthReviewPresentation.offsetText(offset) == text)
    }

    // MARK: - Selection and filtering

    @Test func testOnlyUnflaggedCandidatesStartChecked() {
        let candidates = [
            candidate(index: 0, start: 0, end: 60),
            candidate(index: 1, start: 100, end: 200, status: .duplicate, origin: .existingLibrary),
            candidate(index: 2, start: 300, end: 400, status: .possibleDuplicate, origin: .withinExport),
        ]
        #expect(AppleHealthReviewPresentation.defaultSelection(candidates) == [candidates[0].id])
        #expect(AppleHealthReviewPresentation.readyCount(candidates) == 1)
        #expect(AppleHealthReviewPresentation.flaggedCount(candidates) == 2)
    }

    @Test func testSelectAllReadyAndSelectNoneRestoreTheUnflaggedRows() {
        let candidates = [
            candidate(index: 0, start: 0, end: 60),
            candidate(index: 1, start: 100, end: 200, status: .duplicate, origin: .withinExport),
        ]
        let session = makeSession(candidates)
        session.selectedIDs.insert(candidates[1].id)
        #expect(session.selectedCount == 2)

        session.selectAllReady()
        #expect(session.selectedIDs == [candidates[0].id])

        session.selectNone()
        #expect(session.selectedCount == 0)
    }

    @Test func testSearchMatchesWhatTheTableShowsAndFlaggedOnlyIsASeparateSwitch() {
        let candidates = [
            candidate(index: 0, start: 0, end: 60, activity: "HKWorkoutActivityTypeCycling",
                      route: "apple_health_export/workout-routes/route_2024-01-01.gpx"),
            candidate(index: 1, start: 100, end: 200, status: .duplicate, origin: .withinExport),
        ]
        func filtered(
            _ candidates: [AppleHealthWorkoutCandidate],
            _ query: String,
            _ flaggedOnly: Bool
        ) -> [AppleHealthWorkoutCandidate] {
            AppleHealthReviewPresentation.filtered(candidates, query: query, flaggedOnly: flaggedOnly)
        }
        #expect(filtered(candidates, "cycl", false).map(\.sourceIndex) == [0])
        #expect(filtered(candidates, "hkworkoutactivitytyperunning", false).map(\.sourceIndex) == [1])
        #expect(filtered(candidates, "route_2024-01-01", false).map(\.sourceIndex) == [0])
        #expect(filtered(candidates, "nothing matches", false).isEmpty)

        #expect(filtered(candidates, "", true).map(\.sourceIndex) == [1])
        #expect(filtered(candidates, "duplicate", true).map(\.sourceIndex) == [1])    }

    // MARK: - Report wording

    @Test func testReportHeadlineNamesWhatHappened() {
        #expect(
            AppleHealthImportSummary(report: AppleHealthImportReport(importedWorkoutIDs: [UUID(), UUID()])).headline == "Imported 2 runs"
        )
        #expect(
            AppleHealthImportSummary(report: AppleHealthImportReport(importedWorkoutIDs: [UUID()])).headline == "Imported 1 run"
        )
        #expect(
            AppleHealthImportSummary(report: AppleHealthImportReport(commitFailed: true)).outcome == .failed
        )
        #expect(
            AppleHealthImportSummary(report: AppleHealthImportReport()).outcome == .nothingNew
        )
    }

    @Test func testNonRunningExclusionsArePlainLanguageInReviewAndReport() {
        #expect(AppleHealthReviewPresentation.skippedNonRunningText(0) == nil)
        let singular = "1 non-running workout was skipped. Only running workouts are offered for import."
        let plural = "3 non-running workouts were skipped. Only running workouts are offered for import."
        #expect(AppleHealthReviewPresentation.skippedNonRunningText(1) == singular)
        #expect(AppleHealthReviewPresentation.skippedNonRunningText(3) == plural)
        let report = AppleHealthImportReport(excludedWorkoutsByActivityType: [
            "HKWorkoutActivityTypeCycling": 2, "HKWorkoutActivityTypeWalking": 1,
        ])
        #expect(AppleHealthImportSummary(report: report).lines == [plural])
        #expect(AppleHealthImportSummary(report: AppleHealthImportReport()).lines.isEmpty)
    }

    @Test func testReportStatesDroppedWorkoutsAndUnmatchedRoutesInPlainLanguage() {
        let report = AppleHealthImportReport(
            items: [],
            importedWorkoutIDs: [UUID()],
            droppedWorkoutCount: 3,
            unmatchedRouteReferenceCount: 2
        )
        let summary = AppleHealthImportSummary(report: report)
        #expect(summary.droppedWorkoutCount == 3)
        #expect(summary.unmatchedRouteReferenceCount == 2)
        #expect(summary.lines.count == 2)
        #expect(
            summary.lines[0].contains("The export describes 3 workouts this import cannot read"),
            Comment(rawValue: summary.lines[0])
        )
        #expect(
            summary.lines[1].contains("2 workouts name a route file the archive does not contain"),
            Comment(rawValue: summary.lines[1])
        )
    }

    @Test(arguments: [1, 8])
    func testReportNamesTimeMismatchesWithoutCallingTheirFilesMissing(count: Int) {
        let items = (0..<count).map { index in
            AppleHealthImportItemResult(candidateID: "mismatch-\(index)", activityType: Self.running,
                startSeconds: 0, outcome: .importedWithoutRoute, routeFallbackReason: .routeWindowMismatch)
        }
        let summary = AppleHealthImportSummary(report: AppleHealthImportReport(items: items))
        let expected = count == 1
            ? "1 run imported without a map because its route file didn't match the run's time."
            : "\(count) runs imported without a map because their route file didn't match the run's time."
        #expect(summary.lines == [expected])
    }

    @Test func testReportSeparatesTrimmedRoutesFromUnavailableFilesAndIgnoresDiscardedItems() {
        let items = [
            AppleHealthImportItemResult(candidateID: "trimmed", activityType: Self.running,
                startSeconds: 0, outcome: .imported, wasRouteTrimmed: true),
            AppleHealthImportItemResult(candidateID: "missing", activityType: Self.running,
                startSeconds: 0, outcome: .importedWithoutRoute, routeFallbackReason: .routeFileUnavailable),
            AppleHealthImportItemResult(candidateID: "discarded", activityType: Self.running,
                startSeconds: 0, outcome: .discarded, routeFallbackReason: .routeWindowMismatch, wasRouteTrimmed: true),
        ]
        let report = AppleHealthImportReport(items: items)
        #expect(report.routeWindowMismatchCount == 0)
        #expect(report.trimmedRouteCount == 1)
        let summary = AppleHealthImportSummary(report: report)
        #expect(summary.lines.contains("1 run had its route trimmed to match the run's recorded time."))
        #expect(summary.lines.contains("1 run has no route, because its route file could not be read."))
        #expect(!summary.lines.contains { $0.contains("didn't match") })
    }

    @Test func testReportDistinguishesLeftAloneFromNotSaved() {
        let items = [
            AppleHealthImportItemResult(candidateID: "a", activityType: Self.running,
                                        startSeconds: 0, outcome: .alreadyInLibrary),
            AppleHealthImportItemResult(candidateID: "b", activityType: Self.running,
                                        startSeconds: 100, outcome: .discarded),
            AppleHealthImportItemResult(candidateID: "c", activityType: Self.running,
                                        startSeconds: 200, outcome: .failed),
        ]
        let summary = AppleHealthImportSummary(report: AppleHealthImportReport(items: items))
        #expect(summary.lines.count == 3)
        #expect(summary.lines[0].contains("1 run was already in your library"), Comment(rawValue: summary.lines[0]))
        #expect(summary.lines[1].contains("1 workout could not be read"), Comment(rawValue: summary.lines[1]))
        #expect(summary.lines[2].contains("1 workout was ready to import but not saved"), Comment(rawValue: summary.lines[2]))
        #expect(summary.lines[2].contains("library was left unchanged"), Comment(rawValue: summary.lines[2]))
    }

    /// A pass that saved nothing because every selected workout failed is a
    /// failure, not "nothing new", which promises nothing went wrong.
    @Test func testAPassWhereEveryWorkoutFailedIsReportedAsAFailure() {
        let failed = AppleHealthImportItemResult(
            candidateID: "a", activityType: Self.running, startSeconds: 0, outcome: .failed
        )
        let summary = AppleHealthImportSummary(report: AppleHealthImportReport(items: [failed, failed]))

        #expect(summary.outcome == .failed)
        #expect(summary.headline == "No runs could be imported")
        #expect(summary.lines.contains { $0.contains("2 workouts could not be read") }, "\(summary.lines)")
    }

    @Test func testReportRowTextNeverCallsAStagedWorkoutAFailure() {
        let discarded = AppleHealthImportItemResult(
            candidateID: "a", activityType: Self.running, startSeconds: 0, outcome: .discarded
        )
        #expect(AppleHealthReviewPresentation.itemOutcomeText(discarded) == "Ready but not saved")

        let failed = AppleHealthImportItemResult(
            candidateID: "b", activityType: "HKWorkoutActivityTypeCycling",
            startSeconds: 0, outcome: .failed
        )
        #expect(AppleHealthReviewPresentation.itemOutcomeText(failed) == "Could not be read")
        #expect(AppleHealthReviewPresentation.itemTitle(failed).hasPrefix("Cycling · "))
    }

    // MARK: - Sheet lifecycle

    /// An open review resets the operation state to idle, so every other way
    /// into the library checks for it: its duplicate flags describe the library
    /// as it was scanned, and the import it leads to takes the batch.
    @Test func testOtherImportsWaitWhileAHealthReviewIsOpen() async throws {
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(
                store: SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
            ),
            importService: WorkoutImportService(),
            archiveService: StravaArchiveService(),
            appleHealthArchiveService: AppleHealthArchiveService(),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        present(appState, scanResult(candidates: [candidate(index: 0, start: 1_000, end: 1_600)]))
        #expect(appState.operationState == .idle)

        let gpx = tempDir.appendingPathComponent("run.gpx")
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RunPlayTest"><trk><trkseg>
        <trkpt lat="1.30" lon="103.80"><time>2026-09-01T08:00:00Z</time></trkpt>
        <trkpt lat="1.31" lon="103.80"><time>2026-09-01T08:05:00Z</time></trkpt>
        <trkpt lat="1.32" lon="103.80"><time>2026-09-01T08:10:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """.utf8).write(to: gpx)
        await appState.imports.importWorkout(from: gpx)
        #expect(appState.workouts.isEmpty)

        appState.imports.beginArchiveImport(from: tempDir.appendingPathComponent("strava.zip"))
        #expect(appState.imports.archiveSession == nil)
        #expect(appState.operationState == .idle)
    }

    /// Cancelling while the export is read stops the read. This document is not
    /// a Health export, so a read that ran on would end in an error for a scan
    /// the user had already cancelled.
    @Test func testCancellingTheScanStopsReadingTheExport() async throws {
        let archive = try exportArchive("<NotHealthData/>")
        let appState = makeAppState(cancellingAtExtraction: true)

        appState.imports.beginAppleHealthImport(from: archive)
        await appState.imports.appleHealthTask?.value

        #expect(!appState.showingError, Comment(rawValue: appState.errorMessage ?? ""))
        #expect(appState.imports.appleHealthSession == nil)
        #expect(appState.operationState == .idle)
    }

    @Test func testAFailedScanLeavesNothingOpenOnceItsAlertIsGone() async throws {
        let archive = try exportArchive("<NotHealthData/>")
        let appState = makeAppState(cancellingAtExtraction: false)

        appState.imports.beginAppleHealthImport(from: archive)
        #expect(appState.isModalPresentationActive, "the scan has a sheet")
        await appState.imports.appleHealthTask?.value
        #expect(appState.showingError)
        #expect(appState.isModalPresentationActive)

        appState.closeErrorAlert()
        #expect(!appState.isModalPresentationActive)
    }

    @Test func testCancelledScanCannotUnlockItsReplacementBeforeItFinishes() async throws {
        let archive = try exportArchive(healthDocument(runningFrom: 0, to: 600))
        let extractionRoot = tempDir.appendingPathComponent("extractions")
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer {
            release.signal()
            release.signal()
        }
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(
                store: SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
            ),
            importService: WorkoutImportService(),
            appleHealthArchiveService: AppleHealthArchiveService(
                policy: .default,
                extractionRoot: extractionRoot,
                staleExtractionAge: 3_600,
                availableCapacity: { _ in
                    entered.signal()
                    _ = release.wait(timeout: .now() + 15)
                    return nil
                }
            ),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        appState.imports.beginAppleHealthImport(from: archive)
        let cancelled = try #require(appState.imports.appleHealthTask)
        let waitForEntered: @Sendable () -> Bool = {
            entered.wait(timeout: .now() + 10) == .success
        }
        let began = await Task.detached { waitForEntered() }.value
        #expect(began)
        guard began else { return }
        #expect(appState.isModalPresentationActive, "the scan has a sheet")

        appState.imports.cancelAppleHealthImport()
        #expect(cancelled.isCancelled)
        #expect(!appState.isModalPresentationActive)
        #expect(appState.imports.appleHealthSession == nil)
        // Start again with the same URL while the cancelled task still owns
        // the reader. The second scan cannot finish without a second signal.
        appState.imports.beginAppleHealthImport(from: archive)
        let replacement = try #require(appState.imports.appleHealthTask)
        release.signal()
        await cancelled.value
        #expect(
            appState.operationState == .scanningArchive(filename: archive.lastPathComponent),
            "a stale scan completion must not unlock the active replacement"
        )
        #expect(appState.imports.appleHealthSession == nil)
        #expect(appState.libraryWorkoutIDs.isEmpty)

        release.signal()
        await replacement.value
        #expect(appState.operationState == .idle)
        #expect(appState.imports.appleHealthSession?.candidates.count == 1)
        #expect(!appState.showingError)
        #expect(appState.libraryWorkoutIDs.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: extractionRoot.path) == [])
    }

    /// Bundled demos stand in for an empty library without being in it, so a
    /// Health run at a demo's exact time is neither flagged as already imported
    /// nor skipped by the import.
    @Test func testBundledDemosAreNotTreatedAsLibraryRuns() async throws {
        let appState = makeAppState(cancellingAtExtraction: false)
        appState.libraryLoader.loadSampleWorkouts()
        #expect(appState.libraryWorkoutIDs.isEmpty)
        let demo = try #require(appState.workouts.first)
        let window = try #require(AppleHealthLibraryRunWindow(workout: demo))
        let archive = try exportArchive(healthDocument(runningFrom: window.startSeconds, to: window.endSeconds))

        appState.imports.beginAppleHealthImport(from: archive)
        await appState.imports.appleHealthTask?.value
        #expect(appState.imports.appleHealthSession?.candidates.map(\.status) == [.ready])

        appState.imports.confirmAppleHealthImport()
        await waitForTerminalPhase(appState)
        #expect(appState.imports.appleHealthSession?.report?.addedWorkoutCount == 1)
    }

    @Test func testCancellingTheReviewClosesItAndLeavesTheLibraryUntouched() {
        let appState = makeAppState()
        present(appState, scanResult(candidates: [candidate(index: 0, start: 0, end: 600)]))

        appState.imports.cancelAppleHealthImport()

        #expect(appState.imports.appleHealthSession == nil)
        #expect(appState.operationState == .idle)
        #expect(appState.workouts.isEmpty)
    }

    @Test func testImportKeepsTheHeartRateAndStatesTheExportsOwnDistance() async throws {
        let appState = makeAppState()
        let candidates = [
            candidate(index: 0, start: 0, end: 600, route: nil, heartRateBeats: [150, 152]),
            candidate(index: 1, start: 5_000, end: 6_200, route: nil, distanceMeters: 3_200),
        ]
        present(appState, scanResult(candidates: candidates, dropped: 2, unmatchedRoutes: 1,
                                     excluded: ["HKWorkoutActivityTypeCycling": 3]))

        appState.imports.confirmAppleHealthImport()
        await waitForTerminalPhase(appState)

        #expect(appState.imports.appleHealthSession?.phase == .report)
        #expect(appState.imports.appleHealthSession?.progress.phase == .completed)
        #expect(appState.workouts.count == 2)

        let report = try #require(appState.imports.appleHealthSession?.report)
        #expect(report.importedCount == 2)
        #expect(report.addedWorkoutCount == 2)
        #expect(report.droppedWorkoutCount == 2)
        #expect(report.unmatchedRouteReferenceCount == 1)
        #expect(report.excludedWorkoutsByActivityType == ["HKWorkoutActivityTypeCycling": 3])

        // A normal completion ends on the added outcome, with no cancel notice.
        #expect(!report.wasCancelled)
        let summary = AppleHealthImportSummary(report: report)
        #expect(summary.outcome == .added)
        #expect(summary.headline == "Imported 2 runs")
        #expect(!summary.lines.contains(BatchImportReportPresentation.cancelledNotice))

        let stored = try await appState.workoutDetails.workout(id: #require(report.items[0].importedWorkoutID))
        #expect(appState.workouts.contains(WorkoutSummary(stored)))
        #expect(stored.source == .healthKit)
        #expect(stored.summary.distanceProvenance == .sourceReported)
        #expect(stored.routePoints.isEmpty)
        #expect(stored.heartRateSeries?.count == 2)
        #expect(stored.importProvenance?.provider == .appleHealthExport)
    }

    /// A routed run whose route cannot be read still reaches the library, so the
    /// library is reloaded and the run can be opened from the report.
    @Test func testARunImportedWithoutItsRouteIsReloadedIntoTheLibrary() async throws {
        let appState = makeAppState()
        present(appState, scanResult(candidates: [
            candidate(index: 0, start: 1_000, end: 1_600, route: "apple_health_export/workout-routes/route_1.gpx"),
        ]))

        appState.imports.confirmAppleHealthImport()
        await waitForTerminalPhase(appState)

        let report = try #require(appState.imports.appleHealthSession?.report)
        #expect(report.importedWithoutRouteCount == 1)
        #expect(report.addedWorkoutCount == 1)
        #expect(appState.workouts.map(\.id) == report.importedWorkoutIDs)
    }

    @Test func testImportingTheSameReviewTwiceAddsNothingTheSecondTime() async {
        let appState = makeAppState()
        present(appState, scanResult(candidates: [
            candidate(index: 0, start: 1_000, end: 1_600),
            candidate(index: 1, start: 9_000, end: 9_600),
        ]))
        appState.imports.confirmAppleHealthImport()
        await waitForTerminalPhase(appState)
        #expect(appState.workouts.count == 2)
        appState.imports.dismissAppleHealthSession()

        // The same export read again arrives with every row flagged, so nothing
        // is checked and confirming is a no-op rather than a second copy.
        present(appState, scanResult(candidates: [
            candidate(index: 0, start: 1_000, end: 1_600, status: .duplicate, origin: .existingLibrary),
            candidate(index: 1, start: 9_000, end: 9_600, status: .duplicate, origin: .existingLibrary),
        ]))
        #expect(appState.imports.appleHealthSession?.selectedIDs == [])

        appState.imports.confirmAppleHealthImport()
        await appState.imports.appleHealthTask?.value

        #expect(appState.imports.appleHealthSession?.phase == .reviewing)
        #expect(appState.workouts.count == 2)
        #expect(appState.operationState == .idle)
    }

    @Test func testAFlaggedCandidateImportsWhenTheUserChecksItDeliberately() async {
        let appState = makeAppState()
        let flagged = candidate(
            index: 0, start: 500, end: 1_100,
            status: .possibleDuplicate, origin: .withinExport
        )
        present(appState, scanResult(candidates: [flagged]))
        #expect(appState.imports.appleHealthSession?.selectedCount == 0)

        // Turning the row on by hand is the only way a flagged workout reaches
        // the library, and it must then import like any other.
        appState.imports.appleHealthSession?.selectedIDs.insert(flagged.id)
        appState.imports.confirmAppleHealthImport()
        await waitForTerminalPhase(appState)

        #expect(appState.workouts.count == 1)
        #expect(appState.imports.appleHealthSession?.report?.importedCount == 1)
    }

    // MARK: - A cancelled import ends on a report

    /// Assert the library holds nothing, in memory and on disk. Nothing saved
    /// is exactly the state an import that rolled back leaves behind.
    private func assertLibraryUntouched(
        _ appState: AppState,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        #expect(appState.workouts.isEmpty, "a cancelled import must add nothing", sourceLocation: sourceLocation)
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
        do {
            let saved = try store.loadState()
            #expect(saved == nil, "a cancelled import must save nothing", sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error: \(error)", sourceLocation: sourceLocation)
        }
        let hasActiveBatch = await appState.storeActor?.hasActiveBatch
        #expect(hasActiveBatch == false, "a cancelled import must release the batch", sourceLocation: sourceLocation)
    }

    @Test func testCancellingAfterStagingEndsOnACancelledReportAndLeavesTheLibraryUnchanged() async throws {
        let announcer = RecordingAccessibilityAnnouncer()
        let appState = makeAppState(announcer: announcer)
        let candidates = (0..<6).map { index in
            candidate(index: index, start: Int64(index) * 600, end: Int64(index) * 600 + 500)
        }
        present(appState, scanResult(candidates: candidates))
        let session = try #require(appState.imports.appleHealthSession)

        // Cancel from an observation of progress once two workouts are staged.
        // That fixes the cancel at a point of the pass, after staging and before
        // the commit, instead of racing it.
        let cancelOnceTwoAreStaged = ObservationRecorder()
        cancelOnceTwoAreStaged.start(
            read: { _ = session.progress },
            onChange: {
                if session.progress.stagedCount >= 2 {
                    appState.imports.cancelAppleHealthImport()
                }
            }
        )
        defer { cancelOnceTwoAreStaged.cancel() }

        appState.imports.confirmAppleHealthImport()
        await waitForTerminalPhase(appState)

        // The sheet stays open on a report until the user dismisses it.
        let open = try #require(appState.imports.appleHealthSession, "a cancelled import must not close the sheet")
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(report.wasCancelled)
        #expect(report.discardedCount >= 2, "the staged workouts were rolled back")
        #expect(report.importedCount == 0)
        #expect(report.addedWorkoutCount == 0)

        let summary = AppleHealthImportSummary(report: report)
        #expect(summary.outcome == .cancelled)
        #expect(summary.headline == "Import cancelled")
        #expect(summary.lines.first == BatchImportReportPresentation.cancelledNotice)

        await assertLibraryUntouched(appState)
        #expect(appState.operationState == .idle)
        #expect(appState.isModalPresentationActive, "the report is the open sheet")
        #expect(announcer.messages == ["Import cancelled."], "announced once, when the report appears")

        appState.imports.dismissAppleHealthSession()
        #expect(appState.imports.appleHealthSession == nil)
        #expect(!appState.isModalPresentationActive)
    }

    @Test func testCancellingBeforeAnythingIsStagedEndsOnTheSameCancelledReport() async throws {
        let announcer = RecordingAccessibilityAnnouncer()
        let appState = makeAppState(announcer: announcer)
        present(appState, scanResult(
            candidates: [candidate(index: 0, start: 0, end: 600)],
            dropped: 3,
            unmatchedRoutes: 2,
            excluded: ["HKWorkoutActivityTypeCycling": 5]
        ))

        // The task has not started when the cancel arrives, so the service
        // stops before it stages anything.
        appState.imports.confirmAppleHealthImport()
        let importTask = appState.imports.appleHealthTask
        appState.imports.cancelAppleHealthImport()
        await importTask?.value

        let open = try #require(appState.imports.appleHealthSession, "a cancelled import must not close the sheet")
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(report.wasCancelled)
        #expect(report.items.isEmpty, "nothing had been staged")

        // The scan's own counts survive, so the report does not understate the export.
        #expect(report.droppedWorkoutCount == 3)
        #expect(report.unmatchedRouteReferenceCount == 2)
        #expect(report.excludedWorkoutsByActivityType == ["HKWorkoutActivityTypeCycling": 5])

        let summary = AppleHealthImportSummary(report: report)
        #expect(summary.outcome == .cancelled)
        #expect(summary.lines.first == BatchImportReportPresentation.cancelledNotice)

        await assertLibraryUntouched(appState)
        #expect(appState.operationState == .idle)
        #expect(appState.isModalPresentationActive, "the report is the open sheet")
        #expect(announcer.messages == ["Import cancelled."], "announced once, when the report appears")
    }

    @Test func testACancelledReportSaysNothingWasSavedBeforeAnythingElse() {
        let cancelled = AppleHealthImportSummary(report: AppleHealthImportReport(
            wasCancelled: true,
            droppedWorkoutCount: 1,
            excludedWorkoutsByActivityType: ["HKWorkoutActivityTypeCycling": 2]
        ))
        #expect(cancelled.outcome == .cancelled)
        #expect(cancelled.lines.first == BatchImportReportPresentation.cancelledNotice)
        #expect(cancelled.lines.count > 1, "the export's own counts still follow the notice")

        // Only a cancel carries the notice: a failed commit is never softened by it.
        #expect(
            !(AppleHealthImportSummary(report: AppleHealthImportReport(commitFailed: true))
                .lines.contains(BatchImportReportPresentation.cancelledNotice))
        )
    }
}

@Suite struct AppleHealthReviewCaseTests {
    /// A one-minute 5 km running candidate, as `AppleHealthReviewTests.candidate` builds it.
    private static func candidate(
        status: AppleHealthCandidateStatus = .ready,
        origin: AppleHealthDuplicateOrigin? = nil
    ) -> AppleHealthWorkoutCandidate {
        let activity = "HKWorkoutActivityTypeRunning"
        return AppleHealthWorkoutCandidate(
            id: "0-60-\(activity)-0",
            sourceIndex: 0,
            window: AppleHealthWorkoutWindow(
                startSeconds: 0,
                endSeconds: 60,
                activityType: activity,
                utcOffsetSeconds: 0
            ),
            statistics: [AppleHealthWorkoutStatistic(
                type: "HKQuantityTypeIdentifierDistanceWalkingRunning",
                unit: "km",
                sum: 5
            )],
            routeArchivePath: nil,
            heartRate: [],
            sourceDistanceMeters: 5_000,
            status: status,
            duplicateOrigin: origin
        )
    }

    enum FlagDetailCase: Sendable, CaseIterable, CustomTestStringConvertible {
        case selectedFlaggedRow
        case noFlaggedRowSelected
        case noFlags

        var testDescription: String {
            switch self {
            case .selectedFlaggedRow: "testFlagDetailShowsTheSelectedFlaggedRowsFullReason"
            case .noFlaggedRowSelected: "testFlagDetailSummarizesFlagsWhenNoFlaggedRowIsSelected"
            case .noFlags: "testFlagDetailIsAbsentWhenThereAreNoFlags"
            }
        }
    }

    @Test(arguments: FlagDetailCase.allCases)
    func flagDetailText(_ flagCase: FlagDetailCase) {
        switch flagCase {
        case .selectedFlaggedRow:
            let row = Self.candidate(status: .possibleDuplicate, origin: .existingLibrary)
            #expect(AppleHealthReviewPresentation.flagDetailText(
                selectedCandidate: row, flaggedCount: 2)
                == "Possible duplicate — Overlaps a run already in your library")
        case .noFlaggedRowSelected:
            let expected = "2 rows flagged as duplicates or possible duplicates."
            #expect(AppleHealthReviewPresentation.flagDetailText(
                selectedCandidate: nil, flaggedCount: 2) == expected)
            #expect(AppleHealthReviewPresentation.flagDetailText(
                selectedCandidate: Self.candidate(), flaggedCount: 2) == expected)
            #expect(AppleHealthReviewPresentation.flagDetailText(
                selectedCandidate: nil, flaggedCount: 1)
                == "1 row flagged as a duplicate or possible duplicate.")
        case .noFlags:
            #expect(AppleHealthReviewPresentation.flagDetailText(
                selectedCandidate: nil, flaggedCount: 0) == nil)
        }
    }
}
