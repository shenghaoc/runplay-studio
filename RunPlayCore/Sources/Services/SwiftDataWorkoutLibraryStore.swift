import Foundation
import SwiftData
import Synchronization

/// The workout library in a SwiftData store, `Library.store` in the library
/// folder.
///
/// Every operation has its own `ModelContext`, and a write ends in one
/// `save()`, so it is applied in full or not at all. A context whose save
/// failed is dropped, not rolled back: `ModelContext.rollback()` can crash
/// after a delete.
///
/// The store never deletes its file. If the file cannot be opened, every
/// operation throws and the next one tries again. Only `moveAside(to:)`, which
/// the user asks for, puts a new library in its place; the old one is kept.
public final class SwiftDataWorkoutLibraryStore: Sendable {

    /// Everything the library shows without opening a run.
    struct Library: Sendable {
        var state: WorkoutLibraryState
        /// In library order.
        var summaries: [WorkoutSummary]
        /// Runs whose structured summary values could not be decoded. They
        /// are listed without those values.
        var damagedRunIDs: [UUID]
    }

    /// A run ready to be written.
    struct EncodedWorkout: Sendable {
        let id: UUID
        let data: Data
    }

    private let rootURL: URL
    private let storeURL: URL
    private let openedContainer = Mutex<ModelContainer?>(nil)
    /// Held by each write and each read of a run's data. Core Data traps when
    /// a fetch reads an `.externalStorage` file that a save replaces. A read
    /// waits for one write at most, never for a library pass.
    private let runDataAccess = Mutex(())
    /// Test seam: runs after a write changed its context and before the save.
    private let beforeSave: (@Sendable () throws -> Void)?

    /// Create a store in the given directory. Nothing is opened or created
    /// until the first operation.
    public convenience init(rootURL: URL) {
        self.init(rootURL: rootURL, beforeSave: nil)
    }

    init(rootURL: URL, beforeSave: (@Sendable () throws -> Void)?) {
        self.rootURL = rootURL
        storeURL = rootURL.appendingPathComponent("Library.store", isDirectory: false)
        self.beforeSave = beforeSave
    }

    // MARK: - Contexts

    private func container() throws -> ModelContainer {
        try openedContainer.withLock { opened in
            if let opened { return opened }
            do {
                try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
                try undoUnfinishedMove()
                let schema = Schema([
                    LibraryRecord.self, RunRecord.self, RunPayload.self,
                    TagRecord.self, TagAssignmentRecord.self, SmartCollectionRecord.self,
                    RouteGroupRecord.self, RouteGroupAssignmentRecord.self,
                ])
                let configuration = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
                let container = try ModelContainer(for: schema, configurations: configuration)
                opened = container
                return container
            } catch {
                throw WorkoutLibraryError.libraryUnreadable(
                    coreLocalized("Cannot open \(storeURL.path): \(error.localizedDescription)")
                )
            }
        }
    }

    /// A context for one operation; also used by tests to inspect rows.
    func makeContext() throws -> ModelContext {
        let context = ModelContext(try container())
        context.autosaveEnabled = false
        return context
    }

    private func read<Value>(_ body: (ModelContext) throws -> Value) throws -> Value {
        let context = try makeContext()
        do {
            return try body(context)
        } catch let error as WorkoutLibraryError {
            throw error
        } catch {
            throw WorkoutLibraryError.libraryUnreadable(error.localizedDescription)
        }
    }

    private func write(_ body: (ModelContext) throws -> Void) throws {
        let context = try makeContext()
        do {
            try runDataAccess.withLock { _ in
                try body(context)
                try beforeSave?()
                try context.save()
            }
        } catch let error as WorkoutLibraryError {
            throw error
        } catch let error as WorkoutLibraryStoreError {
            throw error
        } catch {
            throw WorkoutLibraryError.writeFailed(error.localizedDescription)
        }
    }

    // MARK: - Starting fresh

    /// A folder for `moveAside(to:)` that does not exist yet, beside the store
    /// and named after today.
    func unusedFolderForOldLibrary() -> URL {
        let day = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        var folder = rootURL.appendingPathComponent("Old Library \(day)", isDirectory: true)
        var number = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = rootURL.appendingPathComponent("Old Library \(day) (\(number))", isDirectory: true)
            number += 1
        }
        return folder
    }

    /// Move every file of the store into the new folder `folder`. The next
    /// operation creates an empty store. If one file cannot be moved, the
    /// others are put back.
    ///
    /// The files are collected in `unfinishedMoveFolder`, which gets its final
    /// name in one step at the end. So a move that the end of the app
    /// interrupts can be recognized and undone.
    func moveAside(to folder: URL) throws {
        try openedContainer.withLock { opened in
            // The files are closed when the last reference to the container
            // goes. An open store would go on writing in the moved files.
            weak let released = opened
            autoreleasepool { opened = nil }
            if let inUse = released {
                opened = inUse
                throw WorkoutLibraryError.writeFailed(coreLocalized("The library is in use. Try again."))
            }
            do {
                try undoUnfinishedMove()
                try FileManager.default.createDirectory(at: unfinishedMoveFolder, withIntermediateDirectories: true)
                try moveFiles(from: rootURL, to: unfinishedMoveFolder)
                // Fails when `folder` exists, so an earlier library stays.
                try FileManager.default.moveItem(at: unfinishedMoveFolder, to: folder)
            } catch {
                // What cannot go back now is tried again at the next opening.
                try? undoUnfinishedMove()
                throw WorkoutLibraryError.writeFailed(
                    coreLocalized("The library could not be moved: \(error.localizedDescription)")
                )
            }
        }
    }

    private var unfinishedMoveFolder: URL {
        rootURL.appendingPathComponent(".Library_MOVING", isDirectory: true)
    }

    /// Put back what a move that did not finish has moved. The store must not
    /// be opened before this: without its log and its external files, it could
    /// open with runs missing.
    private func undoUnfinishedMove() throws {
        guard FileManager.default.fileExists(atPath: unfinishedMoveFolder.path) else { return }
        try moveFiles(from: unfinishedMoveFolder, to: rootURL)
        // Removes the folder only when it is empty.
        unsafe rmdir(unfinishedMoveFolder.path)
    }

    /// Move the files of the store. Never replaces a file.
    private func moveFiles(from source: URL, to destination: URL) throws {
        for name in [".Library_SUPPORT", "Library.store-wal", "Library.store-shm", "Library.store"] {
            let file = source.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            try FileManager.default.moveItem(at: file, to: destination.appendingPathComponent(name))
        }
    }

    // MARK: - Reading

    /// The state and summaries of the library, or `nil` when nothing has been
    /// saved yet. Never reads a `RunPayload`.
    func loadLibrary() throws -> Library? {
        try read { context in
            let records = try context.fetch(FetchDescriptor<RunRecord>(sortBy: [SortDescriptor(\.position)]))
            guard let state = try Self.state(runs: records, in: context) else { return nil }
            var library = Library(state: state, summaries: [], damagedRunIDs: [])
            library.summaries.reserveCapacity(records.count)
            for record in records {
                let (summary, isDamaged) = record.summary()
                library.summaries.append(summary)
                if isDamaged { library.damagedRunIDs.append(summary.id) }
            }
            return library
        }
    }

    /// The state of the library, or `nil` when nothing has been saved yet.
    public func loadState() throws -> WorkoutLibraryState? {
        try read { try Self.state(runs: Self.runPlaces(in: $0), in: $0) }
    }

    /// The complete workout, if the library lists it. Safe to call while
    /// another operation writes: a save is atomic, so this reads the run
    /// before or after it.
    public func loadWorkout(id: UUID) throws -> RunWorkout {
        let data: Data? = try read { context in
            guard try Self.runRow(id: id, in: context) != nil else { return nil }
            var descriptor = FetchDescriptor<RunPayload>(predicate: #Predicate { $0.workoutID == id })
            descriptor.fetchLimit = 1
            return try runDataAccess.withLock { _ in try context.fetch(descriptor).first?.data }
        }
        guard let data else { throw WorkoutLibraryError.workoutMissing(id) }
        let workout: RunWorkout
        do {
            workout = try JSONDecoder().decode(RunWorkout.self, from: data)
        } catch {
            throw WorkoutLibraryError.workoutCorrupted(id, coreLocalized("Cannot decode: \(error.localizedDescription)"))
        }
        // No load, pass or re-cluster may act on a run that reports another ID.
        guard workout.id == id else {
            throw WorkoutLibraryError.workoutCorrupted(
                id, coreLocalized("The workout's embedded ID does not match its library entry")
            )
        }
        return workout
    }

    /// The library's runs with only the values that belong to the state.
    private static func runPlaces(in context: ModelContext) throws -> [RunRecord] {
        var descriptor = FetchDescriptor<RunRecord>(sortBy: [SortDescriptor(\.position)])
        descriptor.propertiesToFetch = [\.workoutID, \.position, \.isFavorite]
        return try context.fetch(descriptor)
    }

    private static func state(runs: [RunRecord], in context: ModelContext) throws -> WorkoutLibraryState? {
        guard let library = try context.fetch(FetchDescriptor<LibraryRecord>()).first else { return nil }
        var tagIDsByWorkoutID: [UUID: [UUID]] = [:]
        for row in try context.fetch(FetchDescriptor<TagAssignmentRecord>()) {
            tagIDsByWorkoutID[row.workoutID, default: []].append(row.tagID)
        }
        var state = WorkoutLibraryState(
            workoutIDs: runs.map(\.workoutID),
            selectedWorkoutID: library.selectedWorkoutID,
            favoriteWorkoutIDs: Set(runs.lazy.filter(\.isFavorite).map(\.workoutID)),
            tags: try context.fetch(FetchDescriptor<TagRecord>(sortBy: [SortDescriptor(\.position)])).map(\.value),
            tagAssignments: tagIDsByWorkoutID.map { WorkoutTagAssignment(workoutID: $0.key, tagIDs: $0.value) },
            smartCollections: try context.fetch(
                FetchDescriptor<SmartCollectionRecord>(sortBy: [SortDescriptor(\.position)])
            ).map { try $0.value() },
            routeGroups: try context.fetch(FetchDescriptor<RouteGroupRecord>()).map { try $0.value() }
                .sorted { $0.id.uuidString < $1.id.uuidString },
            routeGroupAssignments: try context.fetch(FetchDescriptor<RouteGroupAssignmentRecord>()).map(\.value)
        )
        state.sortAssignmentsDeterministically()
        state.sortRouteGroupAssignmentsDeterministically()
        return state
    }

    // MARK: - Writing

    /// Make `state` the library's state in one save, together with the
    /// complete `workouts`.
    ///
    /// Only rows that differ are written. A run the state no longer lists is
    /// deleted with its data. Each newly listed run must be in `workouts`.
    public func save(_ state: WorkoutLibraryState, writing workouts: [RunWorkout] = []) throws {
        try save(state, summaries: workouts.map(WorkoutSummary.init), payloads: workouts.map(EncodedWorkout.init))
    }

    /// `save(_:writing:)` for runs of which some payloads are stored already.
    func save(_ state: WorkoutLibraryState, summaries: [WorkoutSummary], payloads: [EncodedWorkout]) throws {
        try write { context in
            try Self.writePayloads(payloads, in: context)
            try Self.writeRuns(of: state, summaries: summaries, in: context)
            let library = try context.fetch(FetchDescriptor<LibraryRecord>()).first
            if let library {
                if library.selectedWorkoutID != state.selectedWorkoutID {
                    library.selectedWorkoutID = state.selectedWorkoutID
                }
            } else {
                let library = LibraryRecord()
                library.selectedWorkoutID = state.selectedWorkoutID
                context.insert(library)
            }
            try Self.writeOrganization(of: state, in: context)
        }
    }

    /// Change only the selection. Does nothing when nothing has been saved yet.
    func saveSelection(_ workoutID: UUID?) throws {
        try write { context in
            let library = try context.fetch(FetchDescriptor<LibraryRecord>()).first
            if let library, library.selectedWorkoutID != workoutID {
                library.selectedWorkoutID = workoutID
            }
        }
    }

    /// Change only one run's favourite marker.
    func saveFavorite(_ isFavorite: Bool, workoutID: UUID) throws {
        try write { context in
            guard let row = try Self.runRow(id: workoutID, in: context) else {
                throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
            }
            if row.isFavorite != isFavorite { row.isFavorite = isFavorite }
        }
    }

    /// Whether the library lists this run.
    func lists(workoutID: UUID) throws -> Bool {
        try read { try Self.runRow(id: workoutID, in: $0) != nil }
    }

    private static func runRow(id: UUID, in context: ModelContext) throws -> RunRecord? {
        var descriptor = FetchDescriptor<RunRecord>(predicate: #Predicate { $0.workoutID == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// Replace one listed run: its data and its row, in one save.
    func saveWorkout(_ workout: RunWorkout) throws {
        let payload = try EncodedWorkout(workout)
        try write { context in
            guard let row = try Self.runRow(id: workout.id, in: context) else {
                throw WorkoutLibraryError.workoutMissing(workout.id)
            }
            try row.update(from: WorkoutSummary(workout))
            try Self.writePayloads([payload], in: context)
        }
    }

    // MARK: - Uncommitted runs

    /// Store the data of runs that no row lists yet. They stay invisible
    /// until a save lists them. Never replaces the data of a listed run.
    func savePayloads(_ payloads: [EncodedWorkout]) throws {
        try write { context in
            for payload in payloads where try Self.runRow(id: payload.id, in: context) != nil {
                throw WorkoutLibraryStoreError.duplicateWorkoutID(payload.id)
            }
            try Self.writePayloads(payloads, in: context)
        }
    }

    /// Delete the data of runs the library does not list: all of it, or only
    /// that of `ids`.
    func deleteUnlistedPayloads(among ids: Set<UUID>? = nil) throws {
        try write { context in
            let listed = Set(try Self.runPlaces(in: context).map(\.workoutID))
            for payload in try Self.payloadRows(in: context)
            where !listed.contains(payload.workoutID) && ids?.contains(payload.workoutID) != false {
                context.delete(payload)
            }
        }
    }

    /// Every payload row, without its data.
    private static func payloadRows(in context: ModelContext) throws -> [RunPayload] {
        var descriptor = FetchDescriptor<RunPayload>()
        descriptor.propertiesToFetch = [\.workoutID]
        return try context.fetch(descriptor)
    }

    private static func payloadRows(ids: [UUID], in context: ModelContext) throws -> [RunPayload] {
        var descriptor = FetchDescriptor<RunPayload>(predicate: #Predicate { ids.contains($0.workoutID) })
        descriptor.propertiesToFetch = [\.workoutID]
        return try context.fetch(descriptor)
    }

    // MARK: - Rows

    private static func writePayloads(_ payloads: [EncodedWorkout], in context: ModelContext) throws {
        guard !payloads.isEmpty else { return }
        let rows = try payloadRows(ids: payloads.map(\.id), in: context)
        let rowsByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.workoutID, $0) })
        for payload in payloads {
            if let row = rowsByID[payload.id] {
                row.data = payload.data
            } else {
                context.insert(RunPayload(workoutID: payload.id, data: payload.data))
            }
        }
    }

    private static func writeRuns(
        of state: WorkoutLibraryState, summaries: [WorkoutSummary], in context: ModelContext
    ) throws {
        var rowsByID = Dictionary(uniqueKeysWithValues: try runPlaces(in: context).map { ($0.workoutID, $0) })
        let summariesByID = Dictionary(summaries.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var newIDs: [UUID] = []
        var previousPosition = -1
        for id in state.workoutIDs {
            let row: RunRecord
            if let existing = rowsByID.removeValue(forKey: id) {
                row = existing
                // Positions only have to rise, so removing or appending runs
                // leaves the other rows as they are.
                if row.position <= previousPosition { row.position = previousPosition + 1 }
            } else {
                guard summariesByID[id] != nil else { throw WorkoutLibraryError.workoutMissing(id) }
                row = RunRecord(workoutID: id, position: previousPosition + 1)
                context.insert(row)
                newIDs.append(id)
            }
            previousPosition = row.position
            if let summary = summariesByID[id] { try row.update(from: summary) }
            let isFavorite = state.favoriteWorkoutIDs.contains(id)
            if row.isFavorite != isFavorite { row.isFavorite = isFavorite }
        }
        if !newIDs.isEmpty {
            // Never list a run whose data is not in the store.
            let stored = Set(try payloadRows(ids: newIDs, in: context).map(\.workoutID))
            if let missing = newIDs.first(where: { !stored.contains($0) }) {
                throw WorkoutLibraryError.workoutMissing(missing)
            }
        }
        if !rowsByID.isEmpty {
            for payload in try payloadRows(ids: Array(rowsByID.keys), in: context) {
                context.delete(payload)
            }
            for row in rowsByID.values {
                context.delete(row)
            }
        }
    }

    private static func writeOrganization(of state: WorkoutLibraryState, in context: ModelContext) throws {
        try sync(
            state.tags.enumerated().map { (position: $0.offset, tag: $0.element) },
            in: context,
            rowKey: \TagRecord.tagID,
            key: \.tag.id,
            insert: { TagRecord($0.tag, position: $0.position) },
            update: { row, new in
                if row.position != new.position { row.position = new.position }
                if row.value != new.tag { row.setValue(new.tag) }
            }
        )
        try sync(
            state.tagAssignments.flatMap { assignment in
                assignment.tagIDs.map { TagAssignmentRecord.Key(workoutID: assignment.workoutID, tagID: $0) }
            },
            in: context,
            rowKey: \TagAssignmentRecord.key,
            key: \.self,
            insert: { TagAssignmentRecord(workoutID: $0.workoutID, tagID: $0.tagID) },
            update: { _, _ in }
        )
        try sync(
            state.smartCollections.enumerated().map { (position: $0.offset, collection: $0.element) },
            in: context,
            rowKey: \SmartCollectionRecord.collectionID,
            key: \.collection.id,
            insert: { try SmartCollectionRecord($0.collection, position: $0.position) },
            update: { row, new in
                if row.position != new.position { row.position = new.position }
                if try row.value() != new.collection { try row.setValue(new.collection) }
            }
        )
        try sync(
            state.routeGroups,
            in: context,
            rowKey: \RouteGroupRecord.groupID,
            key: \.id,
            insert: { try RouteGroupRecord($0) },
            update: { row, group in if try row.value() != group { try row.setValue(group) } }
        )
        try sync(
            state.routeGroupAssignments,
            in: context,
            rowKey: \RouteGroupAssignmentRecord.workoutID,
            key: \.workoutID,
            insert: { RouteGroupAssignmentRecord($0) },
            update: { row, assignment in if row.value != assignment { row.setValue(assignment) } }
        )
    }

    /// Makes one table hold exactly `values`: inserts, updates and deletes
    /// the rows that differ.
    private static func sync<Row: PersistentModel, Value, Key: Hashable>(
        _ values: [Value],
        in context: ModelContext,
        rowKey: KeyPath<Row, Key>,
        key: KeyPath<Value, Key>,
        insert: (Value) throws -> Row,
        update: (Row, Value) throws -> Void
    ) throws {
        var rows = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<Row>()).map { ($0[keyPath: rowKey], $0) })
        for value in values {
            if let row = rows.removeValue(forKey: value[keyPath: key]) {
                try update(row, value)
            } else {
                context.insert(try insert(value))
            }
        }
        for row in rows.values {
            context.delete(row)
        }
    }
}

extension SwiftDataWorkoutLibraryStore.EncodedWorkout {
    init(_ workout: RunWorkout) throws {
        do {
            self.init(id: workout.id, data: try JSONEncoder().encode(workout))
        } catch {
            throw WorkoutLibraryError.writeFailed(
                coreLocalized("Cannot encode workout \(workout.id.uuidString): \(error.localizedDescription)")
            )
        }
    }
}
