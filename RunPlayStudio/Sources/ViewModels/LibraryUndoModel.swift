import Foundation

/// Puts library edits on the window's undo stack.
///
/// An edit is recorded after it has been saved, as two steps: one that takes
/// it back and one that makes it again. The steps are asynchronous because
/// the library store is an actor. `UndoManager` runs a handler synchronously,
/// so the handler records the opposite step at once (that puts it on the redo
/// stack) and then starts the step. Steps run one after another, in the order
/// the user asked for them.
///
/// A step that fails leaves the library in a state the remaining steps do not
/// describe, so the model then forgets all of them.
final class LibraryUndoModel {
    /// One direction of an edit. It returns false when the library did not
    /// change as asked.
    typealias Step = () async -> Bool

    /// The window's undo manager. Without one nothing is recorded.
    weak var undoManager: UndoManager?

    /// Called after a step failed and the steps were forgotten.
    var onFailure: () -> Void = {}

    private var lastStep: Task<Void, Never>?

    /// Records an edit that has just been saved. `actionName` follows "Undo"
    /// and "Redo" in the Edit menu.
    func record(_ actionName: String, undo: @escaping Step, redo: @escaping Step) {
        guard let undoManager else { return }
        // A manager that does not group by event needs a group of its own
        // for each edit. Inside undo and redo it makes that group itself.
        let needsGroup = !undoManager.groupsByEvent && !undoManager.isUndoing && !undoManager.isRedoing
        if needsGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { model in
            model.record(actionName, undo: redo, redo: undo)
            model.run(undo)
        }
        undoManager.setActionName(actionName)
        if needsGroup { undoManager.endUndoGrouping() }
    }

    /// Forgets every recorded edit, and with them the deleted runs they hold.
    func forgetAll() {
        undoManager?.removeAllActions(withTarget: self)
    }

    /// Returns when the steps started so far have ended.
    func waitForSteps() async {
        await lastStep?.value
    }

    private func run(_ step: @escaping Step) {
        let earlier = lastStep
        lastStep = Task {
            await earlier?.value
            if await !step() {
                forgetAll()
                onFailure()
            }
        }
    }
}
