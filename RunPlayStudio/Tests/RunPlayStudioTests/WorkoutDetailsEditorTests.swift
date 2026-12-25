import AppKit
import Foundation
import SwiftUI
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// The name and notes of the All Runs inspector: which run an ended edit is
/// saved to, what is not saved, how the fields follow other changes, where a
/// failed save is shown, and what a quit waits for.
@Suite final class WorkoutDetailsEditorTests {
    private let tempDir: URL
    private let morning = WorkoutDetailsEditorTests.makeWorkout("Morning")
    private let evening = WorkoutDetailsEditorTests.makeWorkout("Evening")
    /// An import takes the name from the file, also one over the limit.
    private let longNamed = WorkoutDetailsEditorTests.makeWorkout(String(repeating: "a", count: 300))
    /// Kept for the whole test, because the editor does not own it.
    private var appState: AppState?

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkoutDetailsEditorTests-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    /// Saves fail while this file exists.
    private var failureMarker: URL { tempDir.appendingPathComponent("saves-fail") }

    private static func makeWorkout(_ name: String) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: start),
            source: .gpx,
            routePoints: (0..<5).map { index in
                RoutePoint(
                    timestamp: start.addingTimeInterval(Double(index) * 10),
                    latitude: 37 + Double(index) * 0.0002,
                    longitude: -122,
                    distanceFromStartMeters: Double(index) * 22,
                    elapsedSeconds: Double(index) * 10
                )
            },
            summary: RunSummary(totalDistanceMeters: 88, totalElapsedSeconds: 40)
        )
    }

    /// An app on a saved library of both runs, and its editor, which shows the
    /// morning run.
    private func makeEditor(
        failingSaves: Bool = false
    ) async throws -> (AppState, UndoManager, WorkoutDetailsEditor, WorkoutDetailsDraft) {
        try SwiftDataWorkoutLibraryStore(rootURL: tempDir).save(
            WorkoutLibraryState(workoutIDs: [morning.id, evening.id, longNamed.id], selectedWorkoutID: morning.id),
            writing: [morning, evening, longNamed]
        )
        if failingSaves { try Data().write(to: failureMarker) }
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir) { [failureMarker] in
            if FileManager.default.fileExists(atPath: failureMarker.path) {
                throw WorkoutLibraryError.writeFailed("simulated")
            }
        }
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            importService: nil,
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        self.appState = appState
        await appState.start()
        let manager = UndoManager()
        manager.groupsByEvent = false
        appState.libraryUndo.undoManager = manager
        let editor = appState.detailsEditor
        editor.show(appState.workout(id: morning.id))
        editor.isShown = true
        return (appState, manager, editor, try #require(editor.draft))
    }

    private func metadata(of run: RunWorkout, in appState: AppState) -> WorkoutMetadata? {
        appState.workout(id: run.id)?.metadata
    }

    /// Asks the app delegate to quit, and returns when the app may end.
    private func quit(
        _ editor: WorkoutDetailsEditor, windows: [NSWindow] = []
    ) async -> NSApplication.TerminateReply {
        let delegate = AppDelegate()
        delegate.endEditing = editor.endEditing
        let (quits, continuation) = AsyncStream<Void>.makeStream()
        let reply = delegate.prepareToQuit(windows: windows) {
            #expect(editor.runningSaves == nil)
            continuation.finish()
        }
        if reply == .terminateLater {
            for await _ in quits {}
        }
        return reply
    }

    // MARK: - Saving

    @Test func testAnEndedEditIsSavedAsOneUndoStep() async throws {
        let (appState, manager, editor, draft) = try await makeEditor()

        draft.name = "  Race day "
        draft.notes = "Felt strong"
        // Return, then the focus leaves the field, before the save has ended.
        draft.endEditing()
        draft.endEditing()
        await editor.runningSaves?.value
        editor.show(appState.workout(id: morning.id))

        #expect(metadata(of: morning, in: appState)?.name == "Race day")
        #expect(metadata(of: morning, in: appState)?.notes == "Felt strong")
        #expect(draft.name == "Race day")

        manager.undo()
        await appState.libraryUndo.waitForSteps()
        editor.show(appState.workout(id: morning.id))

        #expect(draft.name == "Morning")
        #expect(draft.notes.isEmpty)
        #expect(!manager.canUndo)

        manager.redo()
        await appState.libraryUndo.waitForSteps()
        editor.show(appState.workout(id: morning.id))

        #expect(draft.name == "Race day")
        #expect(draft.notes == "Felt strong")
    }

    @Test func testNotesOfARunWithALongImportedNameAreSaved() async throws {
        let (appState, _, editor, _) = try await makeEditor()
        editor.show(appState.workout(id: longNamed.id))
        let draft = try #require(editor.draft)

        draft.notes = "Windy"
        draft.endEditing()
        await editor.runningSaves?.value

        #expect(draft.saveError == nil)
        #expect(metadata(of: longNamed, in: appState)?.notes == "Windy")
        #expect(metadata(of: longNamed, in: appState)?.name == longNamed.metadata.name)

        // A name that the user edits keeps the limit.
        draft.name += "b"
        #expect(draft.validationError != nil)
        draft.endEditing()
        await editor.runningSaves?.value
        #expect(metadata(of: longNamed, in: appState)?.name == longNamed.metadata.name)
    }

    @Test func testAnotherSelectedRunDoesNotGetTheEdit() async throws {
        let (appState, _, editor, draft) = try await makeEditor()

        draft.name = "Race day"
        editor.show(appState.workout(id: evening.id))
        // The field reports its lost focus after the selection has changed.
        draft.notes = "Late"
        draft.endEditing()
        await editor.runningSaves?.value

        #expect(metadata(of: morning, in: appState)?.name == "Race day")
        #expect(metadata(of: morning, in: appState)?.notes == "Late")
        #expect(metadata(of: evening, in: appState)?.name == "Evening")
        #expect(metadata(of: evening, in: appState)?.notes == nil)
        #expect(editor.draft?.workoutID == evening.id)
        #expect(editor.draft?.name == "Evening")
    }

    @Test func testAnUnchangedTextIsNotSaved() async throws {
        let (appState, manager, editor, draft) = try await makeEditor()

        draft.endEditing()
        // Only spaces around the same name.
        draft.name = " Morning "
        draft.endEditing()
        await editor.runningSaves?.value

        #expect(metadata(of: morning, in: appState)?.name == "Morning")
        #expect(!manager.canUndo)
    }

    @Test func testAnInvalidTextIsKeptButNotSaved() async throws {
        let (appState, _, editor, draft) = try await makeEditor()
        let tooLong = String(repeating: "n", count: WorkoutMetadataEditingPolicy.default.maxNameScalars + 1)

        draft.name = tooLong
        draft.notes = "Felt strong"
        draft.endEditing()
        await editor.runningSaves?.value

        #expect(draft.name == tooLong)
        #expect(draft.validationError != nil)
        #expect(metadata(of: morning, in: appState)?.name == "Morning")
        #expect(metadata(of: morning, in: appState)?.notes == "Felt strong")
    }

    // MARK: - Edits during a save

    @Test func testNotesTypedDuringARenameKeepTheNewName() async throws {
        let (appState, _, editor, draft) = try await makeEditor()

        draft.name = "Race day"
        editor.show(appState.workout(id: evening.id))
        // Back before the rename has ended.
        editor.show(appState.workout(id: morning.id))
        let again = try #require(editor.draft)
        #expect(again.name == "Race day")
        again.notes = "Windy"
        again.endEditing()
        await editor.runningSaves?.value

        #expect(metadata(of: morning, in: appState)?.name == "Race day")
        #expect(metadata(of: morning, in: appState)?.notes == "Windy")
        #expect(again.name == "Race day")
        #expect(again.notes == "Windy")
    }

    @Test func testTheEarlierNameTypedDuringARenameIsSaved() async throws {
        let (appState, _, editor, draft) = try await makeEditor()

        draft.name = "Race day"
        draft.endEditing()
        draft.name = "Morning"
        draft.endEditing()
        await editor.runningSaves?.value

        #expect(draft.name == "Morning")
        #expect(metadata(of: morning, in: appState)?.name == "Morning")
    }

    /// The field still has the focus when the save ends.
    @Test func testTheEarlierNameStaysInItsFieldWhenARenameEnds() async throws {
        let (appState, _, editor, draft) = try await makeEditor()

        draft.name = "Race day"
        draft.endEditing()
        draft.name = "Morning"
        await editor.runningSaves?.value

        #expect(draft.name == "Morning")
        #expect(metadata(of: morning, in: appState)?.name == "Race day")
        draft.endEditing()
        await editor.runningSaves?.value
        #expect(metadata(of: morning, in: appState)?.name == "Morning")
    }

    /// A save changes only the fields that the user edited.
    @Test func testAnEditOfTheNotesKeepsANameChangedElsewhere() async throws {
        let (appState, _, editor, draft) = try await makeEditor()

        let rename = Task {
            try await appState.libraryOrganization.updateWorkoutMetadata(workoutID: morning.id, name: "Race day", notes: nil)
        }
        draft.notes = "Windy"
        draft.endEditing()
        try await rename.value
        await editor.runningSaves?.value

        #expect(metadata(of: morning, in: appState)?.name == "Race day")
        #expect(metadata(of: morning, in: appState)?.notes == "Windy")
        #expect(draft.name == "Race day")
    }

    // MARK: - Failed saves

    @Test func testAFailedTextIsBackWhenItsRunIsSelectedAgain() async throws {
        let (appState, _, editor, draft) = try await makeEditor(failingSaves: true)

        draft.notes = "Felt strong"
        editor.show(appState.workout(id: evening.id))
        await editor.runningSaves?.value
        #expect(appState.showingError)

        editor.show(appState.workout(id: morning.id))
        let again = try #require(editor.draft)
        #expect(again.notes == "Felt strong")
        #expect(again.saveError == "Write failed: simulated")

        try FileManager.default.removeItem(at: failureMarker)
        again.endEditing()
        await editor.runningSaves?.value
        #expect(again.saveError == nil)
        #expect(metadata(of: morning, in: appState)?.notes == "Felt strong")
    }

    @Test func testAFailedSaveIsShownOnlyUnderItsRun() async throws {
        let (appState, _, editor, draft) = try await makeEditor(failingSaves: true)

        draft.name = "Race day"
        draft.endEditing()
        await editor.runningSaves?.value
        #expect(draft.saveError == "Write failed: simulated")
        #expect(draft.name == "Race day")
        #expect(!appState.showingError)

        // Another selection saves the text again.
        editor.show(appState.workout(id: evening.id))
        await editor.runningSaves?.value
        #expect(editor.draft?.workoutID == evening.id)
        #expect(editor.draft?.saveError == nil)
        #expect(appState.showingError)
        #expect(appState.errorMessage == "Could not save the details of “Morning”: Write failed: simulated")
    }

    @Test func testAFailedSaveIsReportedWhenTheInspectorIsClosed() async throws {
        let (appState, _, editor, draft) = try await makeEditor(failingSaves: true)

        draft.notes = "Felt strong"
        editor.isShown = false
        await editor.runningSaves?.value

        #expect(appState.errorMessage == "Could not save the details of “Morning”: Write failed: simulated")
        #expect(draft.notes == "Felt strong")
    }

    // MARK: - Quitting

    @Test func testQuittingSavesAChangedText() async throws {
        let (_, _, editor, draft) = try await makeEditor()

        draft.name = "Race day"
        draft.notes = "Felt strong"
        #expect(await quit(editor) == .terminateLater)

        let saved = try SwiftDataWorkoutLibraryStore(rootURL: tempDir).loadWorkout(id: morning.id).metadata
        #expect(saved.name == "Race day")
        #expect(saved.notes == "Felt strong")
    }

    @Test func testQuittingWaitsForTheSaveOfARunNoLongerSelected() async throws {
        let (appState, _, editor, draft) = try await makeEditor()

        draft.name = "Race day"
        editor.show(appState.workout(id: evening.id))
        #expect(await quit(editor) == .terminateLater)

        #expect(metadata(of: morning, in: appState)?.name == "Race day")
    }

    @Test func testQuittingWithNothingToSaveEndsAtOnce() async throws {
        let (_, _, editor, draft) = try await makeEditor()
        #expect(await quit(editor) == .terminateNow)

        draft.name = String(repeating: "n", count: WorkoutMetadataEditingPolicy.default.maxNameScalars + 1)
        #expect(await quit(editor) == .terminateNow)
    }

    /// All Runs is not on screen, so nothing tells the editor about the undo.
    @Test func testQuittingDoesNotRepeatAnEditThatWasUndone() async throws {
        let (appState, manager, editor, draft) = try await makeEditor()

        draft.name = "Race day"
        editor.isShown = false
        await editor.runningSaves?.value
        manager.undo()
        await appState.libraryUndo.waitForSteps()

        #expect(await quit(editor) == .terminateNow)
        #expect(metadata(of: morning, in: appState)?.name == "Morning")
    }

    @Test func testAFailedSaveDoesNotStopTheQuit() async throws {
        let (_, _, editor, draft) = try await makeEditor(failingSaves: true)

        draft.name = "Race day"
        #expect(await quit(editor) == .terminateLater)
        #expect(draft.saveError != nil)
    }

    /// A text that the input method is still composing is not in the draft yet.
    @Test(arguments: [true, false])
    func testQuittingTakesOverAComposition(inTheName: Bool) async throws {
        let (_, _, editor, draft) = try await makeEditor()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ComposingFields(draft: draft))
        window.layoutIfNeeded()
        let content = try #require(window.contentView)
        let field: NSView = inTheName
            ? try #require(content.first(NSTextField.self))
            : try #require(content.first(NSTextView.self))
        #expect(window.makeFirstResponder(field))
        let input = try #require(window.firstResponder as? NSTextView)
        input.selectAll(nil)
        input.setMarkedText("ni hao", selectedRange: NSRange(location: 6, length: 0), replacementRange: input.selectedRange())
        #expect(draft.name == "Morning" && draft.notes.isEmpty)

        #expect(await quit(editor, windows: [window]) == .terminateLater)

        let saved = try SwiftDataWorkoutLibraryStore(rootURL: tempDir).loadWorkout(id: morning.id).metadata
        #expect((inTheName ? saved.name : saved.notes) == "ni hao")
    }

    // MARK: - Other changes

    @Test func testAnUnsavedTextSurvivesAnotherChange() async throws {
        let (appState, _, editor, draft) = try await makeEditor()

        draft.notes = "Still typing"
        try await appState.libraryOrganization.updateWorkoutMetadata(workoutID: morning.id, name: "Race day", notes: nil)
        editor.show(appState.workout(id: morning.id))

        #expect(draft.name == "Race day")
        #expect(draft.notes == "Still typing")
    }

    /// Command-Z in a field must not reach the library edits on the window's
    /// undo stack.
    @Test func testTheFieldsHaveTheirOwnUndoHistory() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TextUndoScope { TextField("", text: .constant("Morning")) })
        window.layoutIfNeeded()

        let field = try #require(window.contentView?.first(NSTextField.self))

        #expect(field.undoManager != nil)
        #expect(field.undoManager !== window.undoManager)
    }
}

/// The two text controls of the inspector.
private struct ComposingFields: View {
    @Bindable var draft: WorkoutDetailsDraft

    var body: some View {
        VStack {
            TextField("", text: $draft.name)
            TextEditor(text: $draft.notes)
        }
    }
}

private extension NSView {
    func first<Control: NSView>(_ type: Control.Type) -> Control? {
        self as? Control ?? subviews.lazy.compactMap { $0.first(type) }.first
    }
}
