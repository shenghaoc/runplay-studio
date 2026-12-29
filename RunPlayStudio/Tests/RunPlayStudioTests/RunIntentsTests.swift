import AppIntents
import CoreSpotlight
import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// What Shortcuts and Spotlight get from the library, and how a run they
/// name is opened.
@Suite final class RunIntentsTests {
    private let root: URL
    private let store: SwiftDataWorkoutLibraryStore

    init() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RunIntentsTests-\(UUID())")
        store = SwiftDataWorkoutLibraryStore(rootURL: root)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private static let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeWorkout(_ name: String, startingAfter offset: TimeInterval = 0) -> RunWorkout {
        let start = Self.start.addingTimeInterval(offset)
        return RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: start),
            source: .gpx,
            routePoints: (0..<5).map { (index: Int) -> RoutePoint in
                RoutePoint(
                    timestamp: start.addingTimeInterval(Double(index) * 10),
                    latitude: 37 + Double(index) * 0.0002,
                    longitude: -122,
                    distanceFromStartMeters: Double(index) * 22,
                    elapsedSeconds: Double(index) * 10,
                    heartRateBPM: 150
                )
            },
            summary: RunSummary(totalDistanceMeters: 8_800, totalElapsedSeconds: 40, averageHeartRateBPM: 150)
        )
    }

    /// An app state whose library holds `workouts` but is not loaded yet, as
    /// when the system starts the app for an intent.
    private func closedAppState(_ workouts: [RunWorkout]) throws -> AppState {
        try store.save(WorkoutLibraryState(
            workoutIDs: workouts.map(\.id),
            selectedWorkoutID: workouts.first?.id
        ), writing: workouts)
        return AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
    }

    // MARK: - Entity

    @Test func testEntityHoldsTheNameDateAndDistance() {
        let workout = makeWorkout("Morning Loop")
        let entity = RunEntity(WorkoutSummary(workout))
        #expect(entity.id == workout.id)
        #expect(entity.name == "Morning Loop")
        #expect(entity.date == Self.start)
        #expect(entity.distanceMeters == 8_800)
        #expect(entity.detail.contains(DisplayFormatter.formatDistance(8_800)))
        #expect(entity.detail.contains(Self.start.formatted(date: .abbreviated, time: .shortened)))
    }

    @Test func testIndexedAttributesHoldNoPlaceAndNoHeartRate() {
        let entity = RunEntity(WorkoutSummary(makeWorkout("Morning Loop")))
        for attributes in [entity.attributeSet, CSSearchableItem(appEntity: entity).attributeSet] {
            #expect(attributes.displayName == "Morning Loop")
            #expect(attributes.contentDescription == entity.detail)
            #expect(attributes.contentCreationDate == Self.start)
            #expect(attributes.latitude == nil)
            #expect(attributes.longitude == nil)
            #expect(attributes.namedLocation == nil)
            #expect(attributes.city == nil)
            #expect(attributes.keywords == nil)
            #expect(attributes.textContent == nil)
        }
        #expect(!entity.detail.contains("150"))
    }

    @Test func testShortcutsReadTheValuesThatTheRunHas() throws {
        var workout = makeWorkout("Morning Loop")
        workout.summary = RunSummary(
            totalDistanceMeters: 8_800, totalElapsedSeconds: 2_640, averagePaceSecondsPerKilometer: 300, averageHeartRateBPM: 149.6
        )
        let entity = RunEntity(WorkoutSummary(workout), tagNames: ["Race"])
        #expect(entity.distance == Measurement(value: 8.8, unit: .kilometers))
        #expect(entity.activeTime == Measurement(value: 2_640, unit: .seconds))
        #expect(entity.averagePace == Measurement(value: 300, unit: .seconds))
        #expect(entity.averageHeartRate == 150)
        #expect(entity.tags == ["Race"])

        let empty = RunEntity(WorkoutSummary(RunWorkout(source: .gpx)), tagNames: [])
        #expect(empty.date == nil)
        #expect(empty.distance == nil)
        #expect(empty.activeTime == nil)
        #expect(empty.averagePace == nil)
        #expect(empty.averageHeartRate == nil)
    }

    /// The run that Spotlight gets has a heart rate and a tag in the library.
    @Test func testSpotlightGetsOnlyTheNameDateAndDistance() async throws {
        let appState = try closedAppState([makeWorkout("Morning Loop")])
        await appState.startOnce()
        let id = try #require(appState.workouts.first?.id)
        let tag = try #require(await appState.libraryOrganization.createTag(name: "Race", color: .red))
        appState.workoutLibrary.applyWorkoutTagChange(workoutID: id, tagIDs: [tag.id])

        let shown = try #require(await appState.libraryRuns().first)
        #expect(shown.tags == ["Race"])
        #expect(shown.averageHeartRate == 150)
        let indexed = try #require(appState.indexableLibrary?.runs.first)
        #expect(indexed.name == "Morning Loop")
        #expect(indexed.tags.isEmpty)
        #expect(indexed.averageHeartRate == nil)
        #expect(indexed.averagePace == nil)
        #expect(indexed.activeTime == nil)
    }

    @Test func testTextSearchReadsTheNameAndTheDetail() {
        let entity = RunEntity(WorkoutSummary(makeWorkout("Morning Loop")))
        #expect(entity.matches("morning"))
        #expect(entity.matches("LOOP"))
        #expect(entity.matches(DisplayFormatter.formatDistance(8_800)))
        #expect(!entity.matches("evening"))
    }

    // MARK: - Library runs

    @Test func testRunsComeNewestFirstOnceTheLibraryIsLoaded() async throws {
        let older = makeWorkout("Older")
        let newer = makeWorkout("Newer", startingAfter: 86_400)
        let appState = try closedAppState([older, newer])
        #expect(!appState.hasStarted)

        let runs = await appState.libraryRuns()

        #expect(appState.hasStarted)
        #expect(runs.map(\.name) == ["Newer", "Older"])
    }

    @Test func testBundledDemosAreNotRuns() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let runs = await appState.libraryRuns()
        #expect(!appState.workouts.isEmpty)
        #expect(runs.isEmpty)
    }

    @Test func testTheLibraryIsLoadedOnceForTheWindowAndTheIntents() async throws {
        let workout = makeWorkout("A")
        try store.save(WorkoutLibraryState(workoutIDs: [workout.id], selectedWorkoutID: nil), writing: [workout])
        let recorder = RecordingAccessibilityAnnouncer()
        let appState = AppState(storeActor: WorkoutLibraryStoreActor(store: store), accessibilityAnnouncer: recorder)

        async let window: Void = appState.startOnce()
        async let intent = appState.libraryRuns()
        _ = await (window, intent)
        await appState.startOnce()

        // Each load announces the library.
        #expect(recorder.messages.filter { $0.hasPrefix("Library loaded") }.count == 1)
        #expect(appState.operationState == .idle)
    }

    // MARK: - Open

    @Test func testOpensARunWhenTheAppWasClosed() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try closedAppState(workouts)

        try await appState.openRunFromOutside(id: workouts[1].id)

        #expect(appState.selectedWorkout?.id == workouts[1].id)
        #expect(appState.selectedWorkout?.routePoints.count == 5)
        #expect(appState.workspaceMode == .workout)
    }

    @Test func testTheLastSessionsSelectionDoesNotReplaceTheRunAskedFor() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try closedAppState(workouts)

        // The intent arrives while the library loads; the window then
        // restores the selection it stored.
        async let opened: Void = appState.openRunFromOutside(id: workouts[1].id)
        await appState.startOnce()
        await appState.restoreSelectedWorkoutFromStorage(workouts[0].id.uuidString)
        try await opened

        #expect(appState.selectedWorkout?.id == workouts[1].id)
    }

    /// The window skips its restore while the intent runs; the intent then
    /// fails, so the last session's selection comes back.
    @Test func testAFailedOpenRestoresTheLastSessionsSelection() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B"), makeWorkout("C")]
        let appState = try closedAppState(workouts)
        try store.damageData(of: workouts[2].id)

        let opening = Task { try await appState.openRunFromOutside(id: workouts[2].id) }
        await appState.startOnce()
        await appState.restoreSelectedWorkoutFromStorage(workouts[1].id.uuidString)

        await #expect(throws: RunIntentError.runCouldNotBeOpened) { try await opening.value }
        #expect(appState.selectedWorkout?.id == workouts[1].id)
        #expect(appState.workoutIDToRemember == workouts[1].id)
    }

    /// Startup has already tried to read this run, and its alert is open.
    @Test func testAnUnreadableStartupRunIsReportedAsUnreadable() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try closedAppState(workouts)
        try store.damageData(of: workouts[0].id)

        await #expect(throws: RunIntentError.runCouldNotBeOpened) {
            try await appState.openRunFromOutside(id: workouts[0].id)
        }
        // The same alert says nothing about another run.
        await #expect(throws: RunIntentError.appIsBusy) {
            try await appState.openRunFromOutside(id: workouts[1].id)
        }
    }

    /// The library's selected run could not be read at startup. Once its alert
    /// is gone, whatever keeps the app busy says nothing about that run.
    @Test func testAfterTheAlertOfAnUnreadableRunAnOpenImporterIsBusy() async throws {
        let (appState, id) = try await appStateShowingAFailedRead()
        appState.closeErrorAlert()
        appState.showImporter = true

        await #expect(throws: RunIntentError.appIsBusy) { try await appState.openRunFromOutside(id: id) }
    }

    @Test func testAfterTheAlertOfAnUnreadableRunAnotherErrorIsBusy() async throws {
        let (appState, id) = try await appStateShowingAFailedRead()
        appState.closeErrorAlert()
        appState.presentError("Another error")

        await #expect(throws: RunIntentError.appIsBusy) { try await appState.openRunFromOutside(id: id) }
    }

    @Test func testAnErrorAfterTheAlertOfAnUnreadableRunIsBusy() async throws {
        let (appState, id) = try await appStateShowingAFailedRead()
        appState.presentError("Another error")

        await #expect(throws: RunIntentError.runCouldNotBeOpened) { try await appState.openRunFromOutside(id: id) }
        appState.showingError = false
        // Busy at once, also before the next alert is on screen.
        await #expect(throws: RunIntentError.appIsBusy) { try await appState.openRunFromOutside(id: id) }
        appState.showNextError()
        #expect(appState.errorMessage == "Another error")
        await #expect(throws: RunIntentError.appIsBusy) { try await appState.openRunFromOutside(id: id) }
    }

    /// The app after a startup that could not read the library's selected
    /// run, with the alert about it on screen, and that run's ID.
    private func appStateShowingAFailedRead() async throws -> (AppState, UUID) {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try closedAppState(workouts)
        try store.damageData(of: workouts[0].id)
        await appState.startOnce()
        try #require(appState.showingError)
        try #require(appState.failedOpeningWorkoutID == workouts[0].id)
        return (appState, workouts[0].id)
    }

    @Test func testOpeningLeavesALibraryWorkspace() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try closedAppState(workouts)
        await appState.startOnce()
        appState.navigation.showTrends()

        try await appState.openRunFromOutside(id: workouts[1].id)

        #expect(appState.workspaceMode == .workout)
        #expect(appState.selectedWorkout?.id == workouts[1].id)
    }

    @Test func testADeletedRunIsReported() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try closedAppState(workouts)
        await appState.startOnce()
        await appState.deleteWorkout(id: workouts[1].id)

        await #expect(throws: RunIntentError.runNotInLibrary) {
            try await appState.openRunFromOutside(id: workouts[1].id)
        }
        #expect(await appState.libraryRuns().map(\.id) == [workouts[0].id])
    }

    @Test func testABundledDemoCannotBeOpenedFromOutside() async throws {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        await appState.startOnce()
        let demo = try #require(appState.workouts.first)
        await #expect(throws: RunIntentError.runNotInLibrary) {
            try await appState.openRunFromOutside(id: demo.id)
        }
    }

    @Test func testAnOpenSheetKeepsTheSelection() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try closedAppState(workouts)
        await appState.startOnce()
        appState.showImporter = true

        await #expect(throws: RunIntentError.appIsBusy) {
            try await appState.openRunFromOutside(id: workouts[1].id)
        }
        #expect(appState.selectedWorkout?.id == workouts[0].id)
    }

    @Test func testAnUnreadableRunIsReported() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try closedAppState(workouts)
        await appState.startOnce()
        try store.damageData(of: workouts[1].id)

        await #expect(throws: RunIntentError.runCouldNotBeOpened) {
            try await appState.openRunFromOutside(id: workouts[1].id)
        }
        #expect(appState.selectedWorkout?.id == workouts[0].id)
    }

    @Test func testEveryErrorHasItsOwnText() {
        let texts = [RunIntentError.runNotInLibrary, .appIsBusy, .runCouldNotBeOpened]
            .map { String(localized: $0.localizedStringResource) }
        #expect(Set(texts).count == 3)
        #expect(texts.allSatisfy { !$0.isEmpty })
    }
}
