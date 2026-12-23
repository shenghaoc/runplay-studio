import Foundation

/// File-backed implementation of `WorkoutLibraryPersisting` and
/// `WorkoutBatchStaging`.
///
/// Layout on disk:
/// ```
/// <library-root>/
///   manifest.json
///   workouts/
///     <workout-uuid>.json
/// ```
///
/// All writes use `Data.write(to:options:.atomic)` which performs
/// atomic replacement internally, so a crash mid-write never leaves
/// a half-written destination file.
///
/// Note: All I/O is synchronous. The library stores small JSON files
/// (typically a few KB each), so this is acceptable for the current
/// use case. If large datasets or frequent concurrent access arise,
/// consider moving to async I/O with structured concurrency.
public final class FileWorkoutLibraryStore: WorkoutLibraryPersisting, WorkoutBatchStaging, Sendable {

    private let rootURL: URL
    private let workoutsDirectory: URL
    private let manifestURL: URL

    /// Create a store rooted at the given directory.
    ///
    /// - Parameter rootURL: Directory that will contain `manifest.json` and `workouts/`.
    public init(rootURL: URL) {
        self.rootURL = rootURL
        self.workoutsDirectory = rootURL.appendingPathComponent("workouts", isDirectory: true)
        self.manifestURL = rootURL.appendingPathComponent("manifest.json")
    }

    // Coders are per-operation values: sharing them as stored properties would
    // make this immutable store non-Sendable for no benefit.
    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = LibraryDateParser.decodingStrategy
        return decoder
    }

    // MARK: - Directory Setup

    /// Ensure the root and workouts directories exist.
    public func ensureDirectoriesExist() throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workoutsDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Manifest

    public func loadManifest() throws -> WorkoutLibraryManifest {
        guard manifestURL.isFileURL else {
            throw WorkoutLibraryError.manifestCorrupted(coreLocalized("Only local file URLs are supported"))
        }

        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw WorkoutLibraryError.manifestMissing(coreLocalized("No manifest at \(manifestURL.path)"))
        }

        let data: Data
        do {
            data = try Data(contentsOf: manifestURL)
        } catch {
            throw WorkoutLibraryError.manifestCorrupted(coreLocalized("Cannot read manifest: \(error.localizedDescription)"))
        }

        let manifest: WorkoutLibraryManifest
        do {
            manifest = try Self.makeDecoder().decode(WorkoutLibraryManifest.self, from: data)
        } catch {
            throw WorkoutLibraryError.manifestCorrupted(coreLocalized("Cannot decode manifest: \(error.localizedDescription)"))
        }

        // Keep dangling favourite IDs visible to WorkoutLibraryStoreActor so
        // library recovery can remove and atomically persist them. Saves
        // always normalize the manifest before writing it.
        return manifest
    }

    public func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        try ensureDirectoriesExist()

        var toSave = manifest
        toSave.normalizeForPersistence()

        let data: Data
        do {
            data = try Self.makeEncoder().encode(toSave)
        } catch {
            throw WorkoutLibraryError.writeFailed(coreLocalized("Cannot encode manifest: \(error.localizedDescription)"))
        }

        try atomicWrite(data, to: manifestURL)
    }

    // MARK: - Workout Files

    public func loadWorkout(id: UUID) throws -> RunWorkout {
        let url = workoutURL(for: id)

        guard url.isFileURL else {
            throw WorkoutLibraryError.workoutCorrupted(id, coreLocalized("Only local file URLs are supported"))
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as NSError where Self.isMissingFile(error) {
            throw WorkoutLibraryError.workoutFileMissing(id)
        }

        let workout: RunWorkout
        do {
            workout = try Self.makeDecoder().decode(RunWorkout.self, from: data)
        } catch {
            throw WorkoutLibraryError.workoutCorrupted(id, coreLocalized("Cannot decode: \(error.localizedDescription)"))
        }
        // Every caller asks for a manifest key: a record that reports another
        // ID is unreadable here, so no load, pass, or re-cluster can act on it.
        guard workout.id == id else {
            throw WorkoutLibraryError.workoutCorrupted(
                id,
                coreLocalized("Workout file's embedded ID does not match its manifest key")
            )
        }
        return workout
    }

    public func saveWorkout(_ workout: RunWorkout) throws {
        try ensureDirectoriesExist()

        let url = workoutURL(for: workout.id)
        try validateSnapshotReplacement(at: url, id: workout.id)

        let data: Data
        do {
            data = try Self.makeEncoder().encode(workout)
        } catch {
            throw WorkoutLibraryError.writeFailed(coreLocalized("Cannot encode workout \(workout.id.uuidString): \(error.localizedDescription)"))
        }

        try atomicWrite(data, to: url)
    }

    public func deleteWorkout(id: UUID) throws {
        let url = workoutURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw WorkoutLibraryError.writeFailed(coreLocalized("Cannot delete workout \(id.uuidString): \(error.localizedDescription)"))
        }
    }

    public func workoutExists(id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: workoutURL(for: id).path)
    }

    // MARK: - Helpers

    private func workoutURL(for id: UUID) -> URL {
        workoutsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    private static func isMissingFile(_ error: NSError) -> Bool {
        error.domain == NSCocoaErrorDomain
            && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
    }

    private struct IncompatibleSnapshot: Error {}

    /// Only overwrite an existing snapshot if decoding and encoding retain
    /// all of its original JSON. Added defaults are fine; lost fields, array
    /// entries, and values that decode lossily are not.
    private func validateSnapshotReplacement(at url: URL, id: UUID) throws {
        let previous: Data
        do {
            previous = try Data(contentsOf: url)
        } catch let error as NSError where Self.isMissingFile(error) {
            // A dangling link is still an existing directory entry.
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
                throw error
            }
            return
        }

        let decoded = try Self.makeDecoder().decode(RunWorkout.self, from: previous)
        let original = try JSONSerialization.jsonObject(with: previous)
        let reencoded = try JSONSerialization.jsonObject(with: Self.makeEncoder().encode(decoded))
        guard decoded.id == id, Self.retainsJSON(original, in: reencoded) else {
            throw IncompatibleSnapshot()
        }
    }

    private static func retainsJSON(_ original: Any, in encoded: Any) -> Bool {
        if let original = original as? [String: Any] {
            guard let encoded = encoded as? [String: Any] else { return false }
            return original.allSatisfy { key, value in
                guard let counterpart = encoded[key] else { return false }
                return retainsJSON(value, in: counterpart)
            }
        }
        if let original = original as? [Any] {
            guard let encoded = encoded as? [Any], encoded.count == original.count else { return false }
            return zip(original, encoded).allSatisfy { retainsJSON($0, in: $1) }
        }
        // Compare the JSON representation of scalars so true/false cannot
        // compare equal to NSNumber representations of 1/0.
        if let numeric = original as? NSNumber, let counterpart = encoded as? NSNumber {
            if numeric.intValue == 0 || numeric.intValue == 1 {
                let opts: JSONSerialization.WritingOptions = [.fragmentsAllowed]
                return (try? JSONSerialization.data(withJSONObject: numeric, options: opts))
                    == (try? JSONSerialization.data(withJSONObject: counterpart, options: opts))
            }
        }
        return (original as? NSObject)?.isEqual(encoded) == true
    }

    /// Write data atomically using Foundation's built-in `.atomic` option.
    private func atomicWrite(_ data: Data, to destination: URL) throws {
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            throw WorkoutLibraryError.writeFailed(coreLocalized("Cannot write to \(destination.path): \(error.localizedDescription)"))
        }
    }
}

// MARK: - Batch Staging

extension FileWorkoutLibraryStore {
    private var stagingRoot: URL {
        rootURL.appendingPathComponent(".staging", isDirectory: true)
    }

    private func stagingDirectory(batchID: UUID) -> URL {
        stagingRoot.appendingPathComponent(batchID.uuidString, isDirectory: true)
    }

    private func stagedWorkoutURL(id: UUID, batchID: UUID) -> URL {
        stagingDirectory(batchID: batchID).appendingPathComponent("\(id.uuidString).json")
    }

    public func stageWorkout(_ workout: RunWorkout, batchID: UUID) throws {
        let dir = stagingDirectory(batchID: batchID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let data: Data
        do {
            data = try Self.makeEncoder().encode(workout)
        } catch {
            throw WorkoutLibraryError.writeFailed(
                coreLocalized("Cannot encode staged workout \(workout.id.uuidString): \(error.localizedDescription)")
            )
        }
        try atomicWrite(data, to: stagedWorkoutURL(id: workout.id, batchID: batchID))
    }

    public func promoteStagedWorkouts(ids: [UUID], batchID: UUID) throws {
        try ensureDirectoriesExist()
        var moved: [UUID] = []
        do {
            for id in ids {
                let source = stagedWorkoutURL(id: id, batchID: batchID)
                let dest = workoutURL(for: id)
                guard FileManager.default.fileExists(atPath: source.path) else {
                    throw WorkoutLibraryError.workoutFileMissing(id)
                }
                try FileManager.default.moveItem(at: source, to: dest)
                moved.append(id)
            }
        } catch {
            // Best-effort rollback of moved files for this promote call.
            for id in moved {
                let dest = workoutURL(for: id)
                let source = stagedWorkoutURL(id: id, batchID: batchID)
                if FileManager.default.fileExists(atPath: dest.path) {
                    try? FileManager.default.moveItem(at: dest, to: source)
                }
            }
            if let libraryError = error as? WorkoutLibraryError {
                throw libraryError
            }
            throw WorkoutLibraryError.writeFailed(coreLocalized("Promote failed: \(error.localizedDescription)"))
        }
    }

    public func removeStaging(batchID: UUID) throws {
        let dir = stagingDirectory(batchID: batchID)
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        do {
            try FileManager.default.removeItem(at: dir)
        } catch {
            throw WorkoutLibraryError.writeFailed(
                coreLocalized("Cannot remove staging \(batchID.uuidString): \(error.localizedDescription)")
            )
        }
        // Remove empty .staging root when possible.
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: stagingRoot.path),
           contents.isEmpty {
            try? FileManager.default.removeItem(at: stagingRoot)
        }
    }

    public func cleanupStaleStaging() throws {
        let stagingKind = try? stagingRoot.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard stagingKind?.isDirectory == true, stagingKind?.isSymbolicLink != true else { return }
        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(
                at: stagingRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw WorkoutLibraryError.writeFailed(
                coreLocalized("Cannot list staging root: \(error.localizedDescription)")
            )
        }
        for url in contents where UUID(uuidString: url.lastPathComponent) != nil {
            let kind = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard kind?.isDirectory == true, kind?.isSymbolicLink != true else { continue }
            try? FileManager.default.removeItem(at: url)
        }
        if let remaining = try? FileManager.default.contentsOfDirectory(atPath: stagingRoot.path),
           remaining.isEmpty {
            try? FileManager.default.removeItem(at: stagingRoot)
        }
    }
}
