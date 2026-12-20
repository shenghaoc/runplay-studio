import Foundation
import Combine

enum AppSessionRestorationPhase: Equatable, Sendable {
    case notStarted
    case restoring
    case active
}

/// Coordinates startup restoration and bounded writes for the application
/// session. The application owns this object; its AppState reference is weak
/// so a test or a future scene teardown cannot create a cycle.
@MainActor
final class AppSessionController: ObservableObject {
    @Published private(set) var phase: AppSessionRestorationPhase = .notStarted
    @Published private(set) var lastSaveError: String?

    weak var appState: AppState?

    private let store: any AppSessionStoring
    private let structuralSaveDelay: UInt64
    private let replayCheckpointInterval: UInt64
    private var structuralSaveTask: Task<Void, Never>?
    private var replayCheckpointTask: Task<Void, Never>?
    /// True from a restore that could not finish, because a run of the saved
    /// session could not be read, until the user changes the session. The
    /// saved session is kept meanwhile: a later launch can still restore it.
    private(set) var keepsSavedSession = false

    init(
        appState: AppState,
        store: any AppSessionStoring,
        structuralSaveDelay: UInt64 = 250_000_000,
        replayCheckpointInterval: UInt64 = 1_000_000_000
    ) {
        self.appState = appState
        self.store = store
        self.structuralSaveDelay = structuralSaveDelay
        self.replayCheckpointInterval = replayCheckpointInterval
        appState.replayController.onStateChange = { [weak self] in
            self?.requestSave(replay: true)
        }
        appState.replayController.onPause = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.flush()
            }
        }
    }

    deinit {
        structuralSaveTask?.cancel()
        replayCheckpointTask?.cancel()
    }

    var isRestoring: Bool {
        phase != .active
    }

    /// Runs the library-first startup sequence once for the lifetime of the
    /// application-owned AppState.
    func startIfNeeded() async {
        guard phase == .notStarted, let appState else { return }
        phase = .restoring

        await appState.start()

        let persisted = await store.load()
        if appState.libraryLoadFailed {
            // The manifest could not be read, so the missing collection IDs
            // are not deletions. Keep the saved session untouched until a
            // library actually loads.
            keepsSavedSession = persisted != nil
            await Task.yield()
            phase = .active
            return
        }
        let rawSnapshot = persisted ?? AppSessionSnapshot.safeDefault(
            selectedWorkoutID: appState.selectedWorkout?.id
        )
        let validation = AppSessionValidator.validate(
            rawSnapshot,
            context: appState.sessionValidationContext()
        )
        // The library lists runs but none is selected: the selected run could
        // not be read, and the validation above saw no selection.
        let selectionWasRead = appState.selectedWorkout != nil || appState.libraryWorkoutIDs.isEmpty
        let workspaceWasRestored = await appState.applySessionSnapshot(validation.snapshot)
        keepsSavedSession = persisted != nil && !(selectionWasRead && workspaceWasRestored)
        // Let SwiftUI reconcile the restored selection before accepting any
        // binding callbacks emitted by the initial view tree.
        await Task.yield()
        phase = .active

        // Repair a corrupt/obsolete session after the UI has become active.
        // A missing file is also materialized so the next launch has a stable
        // baseline, but this is still debounced and never blocks startup.
        // A restore that could not finish is not a repair.
        if !keepsSavedSession, persisted == nil || validation.usedFallback {
            requestSave()
        }
    }

    /// Debounce structural changes and throttle replay checkpoints. Replay
    /// callbacks can arrive at 30 fps, so an existing checkpoint must not be
    /// cancelled by each subsequent tick.
    func requestSave(replay: Bool = false) {
        guard phase == .active, let appState, !appState.libraryLoadFailed else { return }
        if replay {
            guard !keepsSavedSession, replayCheckpointTask == nil else { return }
            replayCheckpointTask = Task(name: "saveReplayCheckpoint") { [weak self] in
                guard let self else { return }
                do {
                    try await Task.sleep(nanoseconds: replayCheckpointInterval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                replayCheckpointTask = nil
                await persistCurrentSnapshot()
            }
            return
        }

        // A structural change is the user's: the session is theirs again.
        keepsSavedSession = false
        structuralSaveTask?.cancel()
        structuralSaveTask = Task(name: "saveSessionStructure") { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: structuralSaveDelay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            structuralSaveTask = nil
            await persistCurrentSnapshot()
        }
    }

    /// Cancel a pending debounce and persist the current logical state.
    func flush() async {
        structuralSaveTask?.cancel()
        structuralSaveTask = nil
        replayCheckpointTask?.cancel()
        replayCheckpointTask = nil
        await persistCurrentSnapshot()
    }

    private func persistCurrentSnapshot() async {
        guard phase == .active, !keepsSavedSession, let appState, !appState.libraryLoadFailed else {
            return
        }

        do {
            try await store.save(appState.makeSessionSnapshot())
            lastSaveError = nil
        } catch {
            // Session persistence is best effort. Do not surface a transient
            // alert that would itself be incorrectly restored.
            lastSaveError = error.localizedDescription
        }
    }

    /// Pause replay before an inactive/background transition and flush the
    /// paused logical position.
    func pauseReplayAndFlush() async {
        appState?.replayController.pause()
        await flush()
    }
}
