import Foundation
import Observation
import RunPlayCore

/// The name and notes that the All Runs inspector edits.
///
/// There is no Save button: a text is saved when its editing ends.
@Observable
final class WorkoutDetailsEditor {
    private(set) var draft: WorkoutDetailsDraft?
    /// False while the inspector is closed or All Runs is not on screen.
    var isShown = false {
        didSet {
            if !isShown { draft?.endEditing() }
        }
    }

    /// The last save, which ends after all earlier ones. Nil when no save is
    /// running. It covers every run, also one that is no longer selected.
    @ObservationIgnored
    private(set) var runningSaves: Task<Void, Never>?
    @ObservationIgnored
    private var runningSaveCount = 0
    /// The drafts whose text is not in the library yet, because its save has
    /// not ended or has failed. Selecting such a run again shows its text.
    @ObservationIgnored
    private var unsavedDrafts: [UUID: WorkoutDetailsDraft] = [:]
    private let organization: LibraryOrganizationModel

    init(organization: LibraryOrganizationModel) {
        self.organization = organization
    }

    /// Shows the selected run as it is now. The text of the run shown before
    /// is saved first, to that run.
    func show(_ workout: WorkoutSummary?) {
        if let workout, let draft, draft.workoutID == workout.id {
            draft.follow(workout.metadata)
            return
        }
        draft?.endEditing()
        draft = workout.map { unsavedDrafts[$0.id] ?? WorkoutDetailsDraft($0, editor: self) }
        if let workout { draft?.follow(workout.metadata) }
    }

    /// Saves the text of the shown run. Returns the saves that have not
    /// ended, or nil when there are none.
    func endEditing() -> Task<Void, Never>? {
        draft?.endEditing()
        return runningSaves
    }

    fileprivate func save(_ edit: WorkoutDetailsEdit, of draft: WorkoutDetailsDraft) {
        unsavedDrafts[draft.workoutID] = draft
        runningSaveCount += 1
        runningSaves = Task { [earlier = runningSaves] in
            await earlier?.value
            do {
                try await organization.updateWorkoutMetadata(workoutID: draft.workoutID) { metadata in
                    if let name = edit.name { metadata.name = name }
                    if let notes = edit.notes { metadata.notes = notes }
                }
                if draft.saveEnded(metadata: organization.host?.workout(id: draft.workoutID)?.metadata) {
                    unsavedDrafts[draft.workoutID] = nil
                }
            } catch {
                draft.saveFailed(error)
                reportIfNotShown(error, of: draft)
            }
            runningSaveCount -= 1
            if runningSaveCount == 0 { runningSaves = nil }
        }
    }

    /// The inspector shows the error of its own run. For any other run the
    /// app's error alert names it, unless the run has been deleted.
    private func reportIfNotShown(_ error: any Error, of draft: WorkoutDetailsDraft) {
        guard !isShown || draft !== self.draft, let host = organization.host,
              let name = host.workout(id: draft.workoutID)?.displayName else { return }
        host.presentError(studioLocalized("Could not save the details of “\(name)”: \(error.localizedDescription)"))
    }
}

/// The texts that a save changes. Nil leaves a field as the library has it.
private struct WorkoutDetailsEdit: Equatable {
    var name: String?
    var notes: String?
}

/// The text of one run. It belongs to that run for good, so a field that ends
/// its editing after another run was selected cannot write to the other run.
@Observable
final class WorkoutDetailsDraft {
    let workoutID: UUID
    var name: String
    var notes: String
    /// Why the last save of this run failed.
    private(set) var saveError: String?

    /// The run's metadata as the library last reported it.
    private var saved: WorkoutMetadata
    /// The texts of the saves that have not ended.
    private var queued = WorkoutDetailsEdit()
    private var runningSaveCount = 0
    /// The app's one editor, which outlives its drafts.
    private unowned let editor: WorkoutDetailsEditor
    private let policy = WorkoutMetadataEditingPolicy.default

    fileprivate init(_ workout: WorkoutSummary, editor: WorkoutDetailsEditor) {
        workoutID = workout.id
        name = workout.metadata.name ?? ""
        notes = workout.metadata.notes ?? ""
        saved = workout.metadata
        self.editor = editor
    }

    /// The texts as they will be when the queued saves have ended.
    private var expectedName: String { queued.name ?? saved.name ?? "" }
    private var expectedNotes: String { queued.notes ?? saved.notes ?? "" }

    /// Why a typed text cannot be saved.
    var validationError: String? {
        do {
            _ = try validName()
            _ = try validNotes()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The text to save. The text that the library has is always valid: an
    /// imported name can be longer than the limit for a typed one.
    private func validName() throws -> String {
        if name == expectedName || name == saved.name ?? "" { return name }
        return try policy.normalize(name: name, notes: nil).name ?? ""
    }

    private func validNotes() throws -> String {
        if notes == expectedNotes || notes == saved.notes ?? "" { return notes }
        return try policy.normalize(name: nil, notes: notes).notes ?? ""
    }

    /// Takes over a change made elsewhere, such as an undo. A field with an
    /// unsaved text keeps it.
    func follow(_ metadata: WorkoutMetadata) {
        update(saved: metadata, queued: queued)
    }

    private func update(saved: WorkoutMetadata, queued: WorkoutDetailsEdit) {
        let nameIsTyped = name != expectedName
        let notesAreTyped = notes != expectedNotes
        self.saved = saved
        self.queued = queued
        if !nameIsTyped { name = expectedName }
        if !notesAreTyped { notes = expectedNotes }
    }

    /// Saves the changed texts as one edit. A text that breaks the policy
    /// stays in its field and is not saved.
    func endEditing() {
        saveError = nil
        if let valid = try? validName() { name = valid }
        if let valid = try? validNotes() { notes = valid }
        // Also the texts of the saves that have not ended, in case one fails.
        var edit = queued
        if name != expectedName, (try? validName()) != nil { edit.name = name }
        if notes != expectedNotes, (try? validNotes()) != nil { edit.notes = notes }
        guard edit != queued else { return }
        queued = edit
        runningSaveCount += 1
        editor.save(edit, of: self)
    }

    /// Takes over the run as a save left it. Returns whether that was the last
    /// save.
    fileprivate func saveEnded(metadata: WorkoutMetadata?) -> Bool {
        saveError = nil
        runningSaveCount -= 1
        update(saved: metadata ?? saved, queued: runningSaveCount == 0 ? WorkoutDetailsEdit() : queued)
        return runningSaveCount == 0
    }

    /// The text stays in its field, and the next end of its editing saves it
    /// again.
    fileprivate func saveFailed(_ error: any Error) {
        saveError = error.localizedDescription
        runningSaveCount -= 1
        if runningSaveCount == 0 { queued = WorkoutDetailsEdit() }
    }
}
