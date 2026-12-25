import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Records workspace wiring: transitions, scoping, navigation, and session
/// restoration. All fixtures are synthetic.
@Suite struct PersonalRecordsWorkspaceTests {

    private func makeWorkout(
        name: String,
        id: UUID = UUID(),
        daysAgo: Int,
        distanceMeters: Double = 5_000,
        pace5k: Double? = nil,
        windowStartMeters: Double = 0
    ) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000 - Double(daysAgo) * 86_400)
        var windows: [PersonalRecordWindow] = []
        if let pace5k {
            windows.append(PersonalRecordWindow(
                category: .fastest5km,
                startDistanceMeters: windowStartMeters,
                endDistanceMeters: windowStartMeters + 5_000,
                startElapsedSeconds: 0,
                endElapsedSeconds: pace5k * 5,
                elapsedSeconds: pace5k * 5,
                paceSecondsPerKilometer: pace5k,
                averageHeartRateBPM: 165,
                sourcePointRange: 0..<2
            ))
        }
        var workout = RunWorkout(
            id: id,
            metadata: WorkoutMetadata(name: name, activityType: "running", startDate: start),
            routePoints: [
                RoutePoint(
                    timestamp: start,
                    latitude: 1.3,
                    longitude: 103.8,
                    elapsedSeconds: 0
                ),
                RoutePoint(
                    timestamp: start.addingTimeInterval(1_500),
                    latitude: 1.31,
                    longitude: 103.9,
                    distanceFromStartMeters: distanceMeters,
                    elapsedSeconds: 1_500
                )
            ],
            summary: RunSummary(
                totalDistanceMeters: distanceMeters,
                totalElapsedSeconds: 1_560,
                totalActiveSeconds: 1_500
            )
        )
        workout.personalRecords = WorkoutPersonalRecords(windows: windows)
        return workout
    }

    /// Awaits the records build instead of polling its published state.
    private func waitForReady(_ viewModel: PersonalRecordsViewModel) async -> Bool {
        await viewModel.computeTask?.value
        switch viewModel.loadState {
        case .ready, .empty: return true
        case .failed: return false
        default: return false
        }
    }

    // MARK: - Workspace transitions

    @Test func testEnteringRecordsSetsWorkspaceModeAndKeepsSelection() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "A", daysAgo: 3)
        appState.showLibrary([workout])
        appState.selectWorkout(workout)

        appState.navigation.showPersonalRecords()

        #expect(appState.workspaceMode == .personalRecords)
        #expect(appState.selectedWorkout?.id == workout.id)
        #expect(appState.navigation.sidebarSelection == .personalRecords)
    }

    @Test func testShowRecordsPreselectsActiveSmartCollectionScope() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "A", daysAgo: 3)
        appState.showLibrary([workout])
        let collection = WorkoutSmartCollection(name: "Races", query: WorkoutLibrarySavedQuery())
        appState.libraryOrganization.smartCollections = [collection]
        appState.navigation.showSmartCollection(id: collection.id)

        appState.navigation.showPersonalRecords()

        #expect(
            appState.personalRecords.scope == .smartCollection(collection.id),
            "first Records open preselects the active All Runs collection"
        )

        // An explicit user selection is never overwritten on re-entry.
        appState.personalRecords.scope = .entireLibrary
        appState.navigation.showPersonalRecords()
        #expect(appState.personalRecords.scope == .entireLibrary)
    }

    // MARK: - Record navigation

    @Test func testOpenPersonalRecordSelectsWorkoutSeeksAndHighlights() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(
            name: "Holder", daysAgo: 1, distanceMeters: 10_000, pace5k: 280, windowStartMeters: 2_000
        )
        appState.showLibrary([workout])
        appState.navigation.showPersonalRecords()
        _ = await waitForReady(appState.personalRecords)

        let effort = PersonalRecordsAggregator
            .aggregate(workouts: [workout].summaries)
            .currentHolders[.fastest5km]
        #expect(effort != nil)
        guard let effort else { return }

        appState.navigation.openPersonalRecord(effort)

        #expect(appState.workspaceMode == .workout)
        #expect(appState.selectedWorkout?.id == workout.id)
        #expect(appState.highlightedWorkoutRange?.workoutID == workout.id)
        #expect(appState.highlightedWorkoutRange?.startDistanceMeters == 2_000)
        #expect(appState.highlightedWorkoutRange?.endDistanceMeters == 7_000)
        #expect(appState.workoutDetailTabRaw == "Overview")
        // Sought to the window start, 2 km into the run; a freshly loaded
        // replay sits at distance 0.
        #expect(abs(appState.replayController.state.currentDistance - 2_000) <= 1e-6)

        // Selecting a different workout clears the highlight.
        let other = makeWorkout(name: "Other", daysAgo: 10)
        appState.showLibrary([workout, other])
        appState.selectWorkout(other)
        #expect(appState.highlightedWorkoutRange == nil)
    }

    @Test func testOpenWholeRunRecordSelectsWorkoutWithoutRange() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "Longest", daysAgo: 1, distanceMeters: 12_000)
        appState.showLibrary([workout])
        appState.navigation.showPersonalRecords()
        _ = await waitForReady(appState.personalRecords)

        guard let effort = PersonalRecordsAggregator
            .aggregate(workouts: [workout].summaries)
            .currentHolders[.longestRun] else {
            Issue.record("longest-run holder missing")
            return
        }

        appState.navigation.openPersonalRecord(effort)

        #expect(appState.workspaceMode == .workout)
        #expect(appState.selectedWorkout?.id == workout.id)
        #expect(
            appState.highlightedWorkoutRange == nil,
            "whole-run records open without a window highlight"
        )
    }

    // MARK: - Scoped aggregation through the view model

    @Test func testScopeRespectsCurrentAllRunsQuery() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let inFilter = makeWorkout(name: "Race", id: UUID(), daysAgo: 2, pace5k: 300)
        let outOfFilter = makeWorkout(name: "Training", id: UUID(), daysAgo: 1, pace5k: 250)
        appState.showLibrary([inFilter, outOfFilter])
        appState.navigation.showWorkoutLibrary()
        appState.workoutLibrary.searchText = "Race"

        appState.navigation.showPersonalRecords()
        appState.personalRecords.scope = .currentLibraryFilter
        appState.personalRecords.refreshPersonalRecords()
        let ready = await waitForReady(appState.personalRecords)
        #expect(ready)

        let row = appState.personalRecords.snapshot?.row(for: .fastest5km)
        #expect(
            row?.best?.workoutName == "Race",
            "the scoped table only ranks workouts matching the All Runs query"
        )
        #expect(abs((row?.best?.value ?? 0) - 300) <= 1e-9)
    }

    // MARK: - Commands

    @Test func testWorkspaceCommandOpensRecords() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.showLibrary([makeWorkout(name: "A", daysAgo: 1)])
        appState.navigation.handleWorkspaceCommand(.showPersonalRecords)
        #expect(appState.workspaceMode == .personalRecords)
    }

    @Test func testCommandRegistryCarriesRecordsDefinition() {
        let definition = CommandRegistry.definition(for: .showPersonalRecords)
        #expect(definition.menuTitle == "Records")
        #expect(definition.keyEquivalent == "P")
    }
}

// MARK: - Segments panel record rows

@Suite struct LongRecordSegmentRowTests {

    private func window(
        _ category: PersonalRecordCategory,
        pace: Double = 300
    ) -> PersonalRecordWindow {
        let length = category.nominalWindowDistanceMeters ?? 0
        return PersonalRecordWindow(
            category: category,
            startDistanceMeters: 0,
            endDistanceMeters: length,
            startElapsedSeconds: 0,
            endElapsedSeconds: pace * length / 1_000,
            elapsedSeconds: pace * length / 1_000,
            paceSecondsPerKilometer: pace,
            averageHeartRateBPM: nil,
            sourcePointRange: 0..<2
        )
    }

    @Test func rowsNameTheClockOfTheirTime() throws {
        let row = try #require(
            LongRecordSegmentRow.rows(for: WorkoutPersonalRecords(windows: [window(.fastest5km)])).first
        )
        #expect(row.durationSeconds == 1_500)
        #expect(row.durationLabel == studioLocalized("Elapsed \(row.formattedDuration)"))

        var slowest = row
        slowest.type = .slowest1km
        #expect(slowest.durationLabel == studioLocalized("Active \(row.formattedDuration)"))
        #expect(row.clockHelp != slowest.clockHelp)
        #expect(row.spokenMetrics != slowest.spokenMetrics)
    }

    @Test func testRowsReuseTheStoredWindowIdentityAcrossEvaluations() {
        // The rows are rebuilt on every body evaluation; minting a UUID there
        // re-creates every ForEach row on each replay tick and drops the
        // panel selection.
        let records = WorkoutPersonalRecords(windows: [
            window(.fastest1mile),
            window(.fastest10km)
        ])
        let first = LongRecordSegmentRow.rows(for: records)
        let second = LongRecordSegmentRow.rows(for: records)

        #expect(first.map(\.id) == second.map(\.id))
        #expect(
            Set(first.map(\.id)) == Set(records.windows.map(\.id)),
            "each row carries its stored window's id"
        )
    }

    @Test func testRowsAreShortestFirstWithDistinctPriorities() {
        // Deliberately unsorted, so a shared priority would leave the panel
        // order to a sort that is not guaranteed stable.
        let records = WorkoutPersonalRecords(windows: [
            window(.fastestMarathon),
            window(.fastest1mile),
            window(.fastestHalfMarathon),
            window(.fastest5km),
            window(.fastest10km)
        ])
        let rows = LongRecordSegmentRow.rows(for: records)

        #expect(
            rows.map(\.title) == [
                PersonalRecordCategory.fastest1mile,
                .fastest5km,
                .fastest10km,
                .fastestHalfMarathon,
                .fastestMarathon
            ].map(\.displayName)
        )
        #expect(
            rows.map(\.displayPriority) == Array(LongRecordSegmentRow.firstDisplayPriority
                ..< (LongRecordSegmentRow.firstDisplayPriority + rows.count)),
            "distinct, ascending priorities keep the panel order deterministic"
        )
    }

    @Test func testShortWindowsAndMissingRecordsContributeNoRows() {
        // 400 m and 1 km already appear as their own detected segment kinds.
        let records = WorkoutPersonalRecords(windows: [
            window(.fastest400m),
            window(.fastest1km)
        ])
        #expect(LongRecordSegmentRow.rows(for: records).isEmpty)
        #expect(LongRecordSegmentRow.rows(for: nil).isEmpty)
    }
}

// MARK: - Backfill result reporting

@Suite struct PersonalRecordsBackfillMessageTests {

    private func result(
        computed: Int = 0,
        skipped: Int = 0,
        failed: Int = 0,
        saveFailures: Int = 0
    ) -> WorkoutLibraryStoreActor.PersonalRecordsBackfillResult {
        WorkoutLibraryStoreActor.PersonalRecordsBackfillResult(
            computedCount: computed,
            skippedCount: skipped,
            failedCount: failed,
            saveFailureCount: saveFailures
        )
    }

    @Test func testCancelledPassReportsNoFailureBanner() {
        // A user-cancelled pass computes fewer runs than the library holds
        // but nothing failed, so the banner must stay silent.
        #expect(PersonalRecordsViewModel.personalRecordsBackfillFailureMessage(
            result(computed: 4, skipped: 1)
        ) == nil)
    }

    @Test func testFailureBannerAgreesWithCountAndRetryPath() {
        let analysisOnly = PersonalRecordsViewModel.personalRecordsBackfillFailureMessage(
            result(computed: 2, failed: 1)
        )
        #expect(
            analysisOnly == "1 run could not be analyzed; it will be retried the next time you open Records."
        )

        let saveOnly = PersonalRecordsViewModel.personalRecordsBackfillFailureMessage(
            result(computed: 2, saveFailures: 2)
        )
        #expect(
            saveOnly == "2 runs were analyzed but could not be saved; they will be recomputed on the next launch."
        )

        let both = PersonalRecordsViewModel.personalRecordsBackfillFailureMessage(
            result(failed: 2, saveFailures: 1)
        )
        #expect(
            both == "2 runs could not be analyzed; they will be retried the next time you open Records. "
                + "1 run was analyzed but could not be saved; it will be recomputed on the next launch."
        )
    }
}

// MARK: - Overview standing chips

@Suite struct StandingRecordBadgeTests {

    private func makeHolderWorkout(
        name: String,
        daysAgo: Int,
        pace5k: Double,
        distance: Double = 5_000
    ) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000 - Double(daysAgo) * 86_400)
        var workout = RunWorkout(
            metadata: WorkoutMetadata(name: name, activityType: "running", startDate: start),
            routePoints: [
                RoutePoint(timestamp: start, latitude: 1.3, longitude: 103.8, elapsedSeconds: 0),
                RoutePoint(
                    timestamp: start.addingTimeInterval(1_500),
                    latitude: 1.31, longitude: 103.9,
                    distanceFromStartMeters: distance, elapsedSeconds: 1_500
                )
            ],
            summary: RunSummary(
                totalDistanceMeters: distance,
                totalElapsedSeconds: 1_560,
                totalActiveSeconds: 1_500
            )
        )
        workout.personalRecords = WorkoutPersonalRecords(windows: [
            PersonalRecordWindow(
                category: .fastest5km,
                startDistanceMeters: 0,
                endDistanceMeters: 5_000,
                startElapsedSeconds: 0,
                endElapsedSeconds: pace5k * 5,
                elapsedSeconds: pace5k * 5,
                paceSecondsPerKilometer: pace5k,
                averageHeartRateBPM: nil,
                sourcePointRange: 0..<2
            )
        ])
        return workout
    }

    @Test func testChipsShowOnlyCurrentStandingHolders() {
        // Older run set every record first; a newer, strictly faster run
        // beats the pace records, but the equal-distance longest run stays
        // with the earlier holder (strict improvement only).
        let first = makeHolderWorkout(name: "First", daysAgo: 20, pace5k: 300, distance: 5_000)
        let faster = makeHolderWorkout(name: "Faster", daysAgo: 5, pace5k: 270, distance: 5_000)
        let workouts = [first, faster]

        let fasterBadges = PersonalRecordsViewModel.standingBadges(
            forWorkoutID: faster.id,
            workouts: workouts.summaries
        )
        #expect(fasterBadges.contains {
            $0.category == .fastest5km && $0.valueText == "22:30"
        }, "the strictly faster run holds the 5 km chip (5 km at 270 s/km = 22:30)")

        let firstBadges = PersonalRecordsViewModel.standingBadges(
            forWorkoutID: first.id,
            workouts: workouts.summaries
        )
        #expect(
            !(firstBadges.contains { $0.category == .fastest5km }),
            "a beaten record shows no chip by design"
        )
        #expect(
            firstBadges.contains { $0.category == .longestRun },
            "an exactly equal distance keeps the earlier holder's chip"
        )

        // A workout holding nothing gets no chips at all.
        let elsewhere = makeHolderWorkout(name: "Elsewhere", daysAgo: 1, pace5k: 320, distance: 3_000)
        let allWorkouts = workouts + [elsewhere]
        #expect(PersonalRecordsViewModel.standingBadges(
            forWorkoutID: elsewhere.id,
            workouts: allWorkouts.summaries
        ).isEmpty)
    }
}
