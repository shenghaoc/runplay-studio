import AppIntents
import CoreSpotlight
import CryptoKit
import Foundation
import Observation
import OSLog
import RunPlayCore

/// The library as the main actor hands it to the indexer: two values that
/// are passed without a copy. The entities are made off the main actor.
nonisolated struct LibraryRunsSnapshot: Sendable {
    let workouts: [WorkoutSummary]
    let libraryWorkoutIDs: Set<UUID>

    var runs: [RunEntity] {
        RunEntity.libraryRuns(workouts: workouts, libraryWorkoutIDs: libraryWorkoutIDs)
    }
}

/// The system's on-device index of runs, as `RunSpotlightIndexer` uses it.
/// Tests replace it, so no test writes to the real index.
nonisolated protocol RunSearchIndex: Sendable {
    /// The state that the last completed write stored, or nil.
    func lastState() async throws -> Data?
    /// Remove every run, index `runs`, and store `state`.
    func replaceAll(with runs: [RunEntity], state: Data) async throws
    /// Index and delete the given runs, and store `state`. Fails when the
    /// index does not hold `expectedState`.
    func update(indexing: [RunEntity], deleting: [UUID], expectedState: Data, state: Data) async throws
}

/// Core Spotlight's index of this app's runs.
///
/// Every write is one batch that ends with a client state, so the index
/// and its state change together. Each call uses its own index object: a
/// batch that fails is dropped with it.
nonisolated struct SpotlightRunIndex: RunSearchIndex {
    private static let name = "Runs"

    func lastState() async throws -> Data? {
        let index = CSSearchableIndex(name: Self.name)
        return try await withCheckedThrowingContinuation { continuation in
            index.fetchLastClientState { state, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: state)
                }
            }
        }
    }

    func replaceAll(with runs: [RunEntity], state: Data) async throws {
        let index = CSSearchableIndex(name: Self.name)
        index.beginBatch()
        try await index.deleteAppEntities(ofType: RunEntity.self)
        try await index.indexAppEntities(runs)
        try await index.endBatch(withClientState: state)
    }

    func update(indexing: [RunEntity], deleting: [UUID], expectedState: Data, state: Data) async throws {
        let index = CSSearchableIndex(name: Self.name)
        index.beginBatch()
        if !deleting.isEmpty {
            try await index.deleteAppEntities(identifiedBy: deleting, ofType: RunEntity.self)
        }
        if !indexing.isEmpty {
            try await index.indexAppEntities(indexing)
        }
        try await index.endIndexBatch(expectedClientState: expectedState, newClientState: state)
    }
}

/// Keeps the Spotlight index in step with the library, off the main actor.
///
/// The first library it receives after launch is compared with the state
/// that the index stores; a difference replaces the whole index. A later
/// library changes only the runs that differ. A failed write is followed at
/// once by one write of the whole index; if that fails too, the next library
/// is compared as a whole again.
actor RunSpotlightIndexer {
    private static let logger = Logger(subsystem: "com.shenghaoc.runplay-studio", category: "SpotlightIndex")

    private let index: any RunSearchIndex
    /// The runs that the index holds, or nil when that is not known.
    private var indexed: [UUID: RunEntity]?

    init(index: any RunSearchIndex) {
        self.index = index
    }

    /// False for a library that must never reach the system index: one named
    /// by `RUNPLAY_LIBRARY_ROOT`, and any library during tests.
    nonisolated static func isEnabled(environment: [String: String]) -> Bool {
        let override = environment["RUNPLAY_LIBRARY_ROOT"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return override.isEmpty && environment["XCTestConfigurationFilePath"] == nil
    }

    /// Follow `appState`'s library for the life of the process.
    @MainActor
    @discardableResult
    static func keepInStep(with appState: AppState, index: any RunSearchIndex) -> Task<Void, Never> {
        let indexer = RunSpotlightIndexer(index: index)
        return Task(name: "spotlightIndex", priority: .utility) {
            for await snapshot in Observations({ appState.indexableLibrary }) {
                guard let snapshot else { continue }
                await indexer.sync(snapshot)
            }
        }
    }

    /// Make the index hold exactly the runs of `library`. The entities are
    /// made here, on the actor.
    func sync(_ library: LibraryRunsSnapshot) async {
        await sync(library.runs)
    }

    /// Make the index hold exactly `runs`.
    ///
    /// A write that fails is followed at once by one write of the whole
    /// index: nothing else would try again before the library next changes,
    /// and until then Spotlight could show a deleted run.
    func sync(_ runs: [RunEntity]) async {
        let wanted = Dictionary(runs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let state = Self.state(of: wanted)
        do {
            try await write(wanted, state: state)
            indexed = wanted
        } catch {
            Self.logger.error("Spotlight index not updated: \(error.localizedDescription, privacy: .public)")
            do {
                try await index.replaceAll(with: Array(wanted.values), state: state)
                indexed = wanted
            } catch {
                indexed = nil
                Self.logger.error("Spotlight index not replaced: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The smallest write that makes the index hold `wanted`, or none.
    private func write(_ wanted: [UUID: RunEntity], state: Data) async throws {
        if let indexed {
            let changed = wanted.values.filter { indexed[$0.id]?.looksInSpotlight(like: $0) != true }
            let removed = indexed.keys.filter { wanted[$0] == nil }
            guard !changed.isEmpty || !removed.isEmpty else { return }
            try await index.update(
                indexing: changed,
                deleting: removed,
                expectedState: Self.state(of: indexed),
                state: state
            )
        } else if try await index.lastState() != state {
            try await index.replaceAll(with: Array(wanted.values), state: state)
        }
    }

    /// A digest of what the index shows for `runs`; equal digests mean the
    /// index needs no write.
    nonisolated static func state(of runs: [UUID: RunEntity]) -> Data {
        var hash = SHA256()
        for run in runs.values.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            for field in [run.id.uuidString, run.name, run.detail] {
                hash.update(data: Data(field.utf8))
                hash.update(data: Data([0]))
            }
        }
        return Data(hash.finalize())
    }
}

private extension RunEntity {
    /// Whether Spotlight shows both runs in the same way. Their tags and other
    /// values can differ, because Spotlight does not get them.
    nonisolated func looksInSpotlight(like other: RunEntity) -> Bool {
        id == other.id && name == other.name && date == other.date && distanceMeters == other.distanceMeters
    }
}

extension AppState {
    /// The library to index, or nil while there is none to trust: before
    /// startup ends, without a library store, while a library loads, and after
    /// a failed load, when the demos are on screen in place of the runs.
    ///
    /// A library that nothing was saved to yet has no runs, so the entries of
    /// a library that was moved aside go.
    var indexableLibrary: LibraryRunsSnapshot? {
        guard hasStarted, storeActor != nil, operationState != .loadingLibrary, !libraryLoadFailed else { return nil }
        return LibraryRunsSnapshot(workouts: workouts, libraryWorkoutIDs: libraryWorkoutIDs)
    }
}
