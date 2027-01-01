import Foundation
import Observation
import RunPlayCore

/// One plain-word search of All Runs at a time. It belongs to the sentence,
/// the filters and the collection that it started with. A change of any of
/// them ends it, and so does leaving the page.
@Observable
final class PlainWordSearch {
    enum Phase: Equatable {
        case idle
        case reading
        /// The sentence has no filter or order, so nothing changed.
        case notUnderstood
        case failed
        /// The library shows the result of a sentence.
        case applied
    }

    /// What a search or its result belongs to.
    private struct Scope: Equatable {
        var query: WorkoutLibrarySavedQuery
        var collectionID: UUID?
    }

    private(set) var phase: Phase = .idle
    @ObservationIgnored
    private var scope: Scope?
    /// The search and filters that the applied sentence replaced.
    @ObservationIgnored
    private var replaced: WorkoutLibrarySavedQuery?
    /// The search text that the applied sentence left, such as a name.
    private var leftover: String?
    private let reader: PlainWordReader
    @ObservationIgnored
    private(set) var task: Task<Void, Never>?

    init(reader: PlainWordReader) {
        self.reader = reader
    }

    deinit {
        task?.cancel()
    }

    /// Whether to offer the search. What a sentence left over is read already.
    func isOffered(in library: WorkoutLibraryViewModel) -> Bool {
        reader.isAvailable() && library.searchText != leftover
    }

    /// Read the search text once its normal search has found no runs. The
    /// button and Return in the search field both do this.
    func start(in library: WorkoutLibraryViewModel) {
        guard isOffered(in: library), phase != .reading else { return }
        cancel()
        let scope = Scope(query: library.currentSavedQuery(), collectionID: library.activeCollectionID)
        self.scope = scope
        task = Task { [weak self, weak library] in
            await library?.finishQuery()
            guard !Task.isCancelled, let self, let library, library.foundNoRuns else { return }
            phase = .reading
            let reading = try? await reader.read(scope.query.searchText, library.tags.map(\.name))
            guard !Task.isCancelled else { return }
            guard library.activeCollectionID == scope.collectionID else {
                phase = .idle
                return
            }
            finish(reading, in: library)
        }
    }

    private func finish(_ reading: PlainWordReading?, in library: WorkoutLibraryViewModel) {
        guard let reading else {
            phase = .failed
            return library.announce(.plainWordSearchFailed)
        }
        let before = library.currentSavedQuery()
        guard library.apply(reading) else {
            phase = .notUnderstood
            return library.announce(.plainWordSearchNotUnderstood)
        }
        replaced = before
        scope = Scope(query: library.currentSavedQuery(), collectionID: library.activeCollectionID)
        leftover = library.searchText
        phase = .applied
    }

    /// Go back to the words and filters from before the applied sentence.
    func undo(in library: WorkoutLibraryViewModel) {
        guard phase == .applied, let replaced else { return }
        phase = .idle
        library.replaceQuery(searchText: replaced.searchText, filter: replaced.filter, sort: replaced.sort)
    }

    /// End a search that waits or reads. A result or message stays.
    func cancel() {
        task?.cancel()
        task = nil
        if phase == .reading { phase = .idle }
    }

    /// The library is about to run `query`.
    func libraryWillQuery(_ query: WorkoutLibrarySavedQuery, collectionID: UUID?) {
        guard Scope(query: query, collectionID: collectionID) != scope else { return }
        cancel()
        phase = .idle
        if query.searchText != leftover { leftover = nil }
    }
}

extension WorkoutLibraryViewModel {
    var activeCollectionID: UUID? {
        guard case .smartCollection(let id, _) = queryContext else { return nil }
        return id
    }

    /// Wait for the normal search, and for one that replaces it meanwhile.
    fileprivate func finishQuery() async {
        while let running = queryTask {
            await running.value
            if running == queryTask { return }
        }
    }

    /// Whether the normal search of the current text has finished with no runs.
    fileprivate var foundNoRuns: Bool {
        loadState == .emptySearch(query: searchText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The applied plain-word search in words, or nil when the search or
    /// filters have changed since.
    var plainWordSummary: String? {
        guard plainWordSearch.phase == .applied else { return nil }
        return WorkoutSmartCollectionQuerySummary.make(query: currentSavedQuery(), tagsByID: tagsByID)
    }

    /// Replace the search and filters with what `reading` says. False, and
    /// no change, when it says nothing usable.
    fileprivate func apply(_ reading: PlainWordReading) -> Bool {
        guard let query = PlainWordQuery(reading, tags: tags, now: nowProvider(), calendar: calendar) else {
            return false
        }
        replaceQuery(searchText: query.searchText, filter: query.filter, sort: query.sort ?? sort)
        return true
    }
}
