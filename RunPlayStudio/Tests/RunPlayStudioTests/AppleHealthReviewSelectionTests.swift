import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// Space toggles the import checkbox of the rows selected in the review table.
///
/// The rule is `AppleHealthReviewPresentation.toggledImportSelection`; the
/// session applies it to the rows the table shows; the view only forwards the
/// key. Every value here is invented.
@Suite struct AppleHealthReviewSelectionTests {

    // MARK: - The rule

    /// Any unchecked row in the selection means check them all, so a second
    /// press unchecks all of them rather than flipping each one back.
    @Test func testAMixedSelectionIsCheckedThenUncheckedAsOne() {
        let once = AppleHealthReviewPresentation.toggledImportSelection(["a", "z"], togglingRows: ["a", "b"])
        #expect(once == ["a", "b", "z"])
        #expect(
            AppleHealthReviewPresentation.toggledImportSelection(once, togglingRows: ["a", "b"]) == ["z"]
        )
    }

    // MARK: - Cancel

    /// Only saving the library cannot be interrupted.
    @Test(arguments: [
        (AppleHealthImportProgress.Phase.importing, true),
        (.staging, true),
        (.committing, false),
    ])
    func testCancelIsAvailableUntilTheLibraryIsSaved(phase: AppleHealthImportProgress.Phase, expected: Bool) {
        #expect(AppleHealthReviewPresentation.canCancel(during: phase) == expected)
    }

    // MARK: - The session

    @Test func testSpaceOnOneRowUpdatesTheCountAndTheImportButton() {
        let session = makeSession(readyCount: 3)
        #expect(session.selectedCount == 3)

        session.tableSelection = ["ready-1"]
        #expect(session.toggleImportForTableSelection())
        #expect(session.selectedIDs == ["ready-0", "ready-2"])
        #expect(session.selectedCount == 2)
        #expect(importTitle(session) == "Import 2 Workouts")

        #expect(session.toggleImportForTableSelection())
        #expect(session.selectedCount == 3)
        #expect(importTitle(session) == "Import 3 Workouts")
    }

    /// A flagged row starts unchecked and toggles like any other; with nothing
    /// else checked, the Import button goes from disabled to enabled and back.
    @Test func testAFlaggedRowTogglesLikeAnyOtherAndEnablesImport() {
        let session = makeSession(readyCount: 0, flaggedCount: 1)
        #expect(session.selectedCount == 0)
        #expect(importTitle(session) == "Import 0 Workouts")
        #expect(!AppleHealthReviewPresentation.canImport(selectedCount: session.selectedCount))

        session.tableSelection = ["flagged-0"]
        session.toggleImportForTableSelection()
        #expect(session.selectedIDs == ["flagged-0"])
        #expect(importTitle(session) == "Import 1 Workout")
        #expect(AppleHealthReviewPresentation.canImport(selectedCount: session.selectedCount))

        session.toggleImportForTableSelection()
        #expect(session.selectedCount == 0)
        #expect(!AppleHealthReviewPresentation.canImport(selectedCount: session.selectedCount))
    }

    /// A row hidden by "Flagged only" keeps its checkbox even if it stayed
    /// selected; with only hidden rows selected, Space toggles nothing.
    @Test func testARowTheTableHidesIsNotToggled() {
        let session = makeSession(readyCount: 1, flaggedCount: 1)
        session.flaggedOnly = true
        session.tableSelection = ["ready-0", "flagged-0"]

        #expect(session.toggleImportForTableSelection())
        #expect(session.selectedIDs == ["ready-0", "flagged-0"])

        session.tableSelection = ["ready-0"]
        #expect(!session.toggleImportForTableSelection())
        #expect(session.selectedIDs == ["ready-0", "flagged-0"])
    }

    // MARK: - Fixtures

    private func importTitle(_ session: AppleHealthImportSession) -> String {
        AppleHealthReviewPresentation.importButtonTitle(selectedCount: session.selectedCount)
    }

    /// Ready rows start checked, flagged rows unchecked, as in a real review.
    private func makeSession(readyCount: Int, flaggedCount: Int = 0) -> AppleHealthImportSession {
        func candidate(_ id: String, _ index: Int, flagged: Bool) -> AppleHealthWorkoutCandidate {
            let start = Int64(1_700_000_000 + index * 86_400)
            return AppleHealthWorkoutCandidate(
                id: id,
                sourceIndex: index,
                window: AppleHealthWorkoutWindow(
                    startSeconds: start,
                    endSeconds: start + 1_800,
                    activityType: "HKWorkoutActivityTypeRunning",
                    utcOffsetSeconds: 0
                ),
                status: flagged ? .duplicate : .ready,
                duplicateOrigin: flagged ? .existingLibrary : nil
            )
        }
        let candidates = (0..<readyCount).map { candidate("ready-\($0)", $0, flagged: false) }
            + (0..<flaggedCount).map { candidate("flagged-\($0)", readyCount + $0, flagged: true) }
        let result = AppleHealthArchiveScanResult(
            scan: AppleHealthExportScan(
                workouts: candidates.map {
                    AppleHealthExportScan.WorkoutEntry(
                        window: $0.window, statistics: [], routeArchivePath: nil, heartRate: []
                    )
                },
                droppedWorkoutCount: 0
            ),
            candidates: candidates,
            exportXMLEntryPath: "apple_health_export/export.xml",
            usedCaseInsensitiveXMLLookup: false,
            report: AppleHealthArchiveReport(
                workoutCount: candidates.count,
                candidateCount: candidates.count,
                duplicateCandidateCount: flaggedCount,
                droppedWorkoutCount: 0,
                unmatchedRouteReferenceCount: 0,
                routeEntryCount: 0,
                entryCount: 1,
                uncompressedXMLBytes: 0
            )
        )
        return AppleHealthImportSession(
            archiveURL: FileManager.default.temporaryDirectory.appendingPathComponent("export.zip"),
            scanResult: result,
            securityScoped: false
        )
    }
}

@Suite struct AppleHealthReviewSelectionCaseTests {
    @Test(arguments: [
        ("testOneUncheckedRowBecomesChecked", ["a"], ["b"], ["a", "b"]),
        ("testOneCheckedRowBecomesUnchecked", ["a", "b"], ["b"], ["a"]),
        ("testNoSelectedRowsChangeNothing", ["a"], [], ["a"]),
    ] as [(String, Set<String>, Set<String>, Set<String>)])
    func toggledImportSelectionRule(
        _ name: String, _ checked: Set<String>, _ toggling: Set<String>, _ expected: Set<String>
    ) {
        #expect(AppleHealthReviewPresentation.toggledImportSelection(checked, togglingRows: toggling) == expected)
    }
}
