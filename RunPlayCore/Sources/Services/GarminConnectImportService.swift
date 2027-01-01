import Foundation
import ZIPFoundation

/// The runs that a Garmin Connect list offers.
public struct GarminConnectScanResult: Sendable {
    /// The runs an import downloads, oldest first.
    var newRuns: [GarminConnectActivity] = []
    public internal(set) var counts = WorkoutBatchScanCounts()
}

/// Imports the user's runs from Garmin Connect, one download at a time.
///
/// Nothing is written to disk before the one library commit at the end.
public actor GarminConnectImportService {
    public let client: GarminConnectClient
    private let policy: WorkoutArchiveSecurityPolicy
    /// A list with this many pages that hold no readable run has a form that
    /// the app does not know.
    static let maxUnreadablePageCount = 10

    public init(client: GarminConnectClient = GarminConnectClient(), policy: WorkoutArchiveSecurityPolicy = .default) {
        self.client = client
        self.policy = policy
    }

    // MARK: - Scan

    /// Lists the runs that started on or after the day of `startDate`.
    ///
    /// A run that the library holds is found by its Garmin activity ID, or by
    /// its time: a run from another source, such as a Strava archive, that
    /// covers the same time is the same run.
    public func scan(
        from startDate: Date, timeZone: TimeZone = .current, existingWorkouts: [WorkoutSummary]
    ) async throws -> GarminConnectScanResult {
        let day = startDate.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
        var seen = Set<Int64>()
        var activities: [GarminConnectActivity] = []
        var result = GarminConnectScanResult()
        var offset = 0
        var unreadablePageCount = 0
        // Garmin documents no maximum page size, so only an empty page is the
        // end. A page that only repeats runs ends it too, or a server that
        // ignores `start` would never stop.
        while true {
            let page = try await client.runs(from: day, offset: offset)
            offset += page.count
            let readable = page.compactMap(\.self)
            let new = readable.filter { seen.insert($0.activityId).inserted }
            guard !page.isEmpty, readable.isEmpty || !new.isEmpty else { break }
            if readable.isEmpty {
                unreadablePageCount += 1
                guard unreadablePageCount < Self.maxUnreadablePageCount else {
                    throw GarminConnectError.unusableAnswer(status: 200)
                }
            }
            result.counts.unreadableCount += page.count - readable.count
            activities += new
            guard activities.count <= policy.maxCandidateActivityCount else {
                throw GarminConnectError.tooManyRuns(limit: policy.maxCandidateActivityCount)
            }
        }

        let garminIDs = Set(existingWorkouts.compactMap(\.importProvenance)
            .filter { $0.provider == .garminConnect }.compactMap(\.providerActivityID))
        let library = AppleHealthLibraryRunWindow.windows(for: existingWorkouts)
        let windows = activities.map(Self.window)
        let firstSecond = (library + windows.compactMap(\.self)).map(\.startSeconds).min() ?? 0
        var stored = AppleHealthWorkoutCandidateBuilder.OccupiedTime(firstSecond: firstSecond)
        for window in library { stored.insert(window) }

        for (activity, window) in zip(activities, windows) {
            if garminIDs.contains(String(activity.activityId)) || window.map(stored.contains) == true {
                result.counts.alreadyImportedCount += 1
            } else if window.map(stored.overlaps) == true {
                result.counts.possibleDuplicateCount += 1
            } else if activity.manualActivity == true {
                result.counts.unreadableCount += 1
            } else {
                result.newRuns.append(activity)
            }
        }
        // Garmin lists the newest first, and the next import starts at the
        // newest saved run. Oldest first, so an import that ends early leaves
        // no older run behind. A run without a usable start time comes last,
        // because its file can hold a later date than the others.
        result.newRuns.sort {
            (Self.window(of: $0)?.startSeconds ?? .max) < (Self.window(of: $1)?.startSeconds ?? .max)
        }
        result.counts.newCount = result.newRuns.count
        return result
    }

    private static func window(of activity: GarminConnectActivity) -> AppleHealthLibraryRunWindow? {
        // A time outside these years is damaged, and would overflow below.
        guard let begin = activity.beginTimestamp, (0..<4_102_444_800_000).contains(begin) else { return nil }
        let start = Double(begin) / 1_000
        let elapsed = min(max(activity.elapsedDuration ?? 0, 0), 31_536_000)
        return AppleHealthLibraryRunWindow(
            startSeconds: Int64(start.rounded()), endSeconds: Int64((start + elapsed).rounded())
        )
    }

    // MARK: - Import

    /// Downloads and imports the new runs of a scan, in one library commit.
    ///
    /// A run that cannot be read is reported and the rest continue. When
    /// Garmin refuses the key, asks for a pause, has a server error or cannot
    /// be reached, the downloads stop, and the runs that are complete are saved.
    public func importNewRuns(
        of scan: GarminConnectScanResult,
        existingWorkouts: [WorkoutSummary],
        storeActor: WorkoutLibraryStoreActor,
        elevationCorrection: DEMImportElevationCorrection? = nil,
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void = { _ in }
    ) async throws -> WorkoutBatchImportReport {
        let runs = scan.newRuns
        let reader = WorkoutArchiveReader(policy: policy)
        var hashes = Set(existingWorkouts.compactMap { $0.importProvenance?.contentSHA256?.lowercased() })
        return try await WorkoutBatchImport.run(
            count: runs.count,
            unreadableInScanCount: scan.counts.unreadableCount,
            // The network sets the pace, and a wider window would download
            // more runs before the first one counts as done.
            parseWindow: 2,
            into: storeActor,
            elevationCorrection: elevationCorrection,
            progress: progress,
            read: { index -> WorkoutBatchRead<Download> in
                let run = runs[index]
                do {
                    let zip = try await client.originalFile(of: run.activityId, limit: policy.maxCompressedEntryBytes)
                    let file = try reader.activityFile(inZIP: zip)
                    let hash = ContentHasher.sha256Hex(of: file.bytes)
                    guard hashes.insert(hash).inserted else { return .item(.skipped) }
                    return .parse(Download(run: run, file: file, hash: hash), byteCount: file.bytes.count)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as GarminConnectError where error.stopsImport {
                    return .stop(error.localizedDescription)
                } catch {
                    return .item(Self.failure(of: run, error))
                }
            },
            parse: { try Self.workout(from: $0) }
        )
    }

    private struct Download: Sendable {
        let run: GarminConnectActivity
        let file: WorkoutArchiveReader.ActivityFile
        let hash: String
    }

    private static func workout(from download: Download) throws -> WorkoutBatchItem {
        let run = download.run
        do {
            var workout = try WorkoutImporterFactory.importWorkout(from: WorkoutImportInput(
                data: download.file.bytes,
                fileExtension: download.file.format.fileExtension,
                suggestedName: download.file.name,
                provenance: WorkoutImportProvenance(
                    provider: .garminConnect,
                    providerActivityID: String(run.activityId),
                    contentSHA256: download.hash,
                    originalFilename: download.file.name
                )
            ))
            if let name = run.activityName, !name.isEmpty { workout.metadata.name = name }
            return .workout(workout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return failure(of: run, error)
        }
    }

    private static func failure(of run: GarminConnectActivity, _ error: any Error) -> WorkoutBatchItem {
        let name = run.activityName.flatMap { $0.isEmpty ? nil : $0 } ?? String(run.activityId)
        return .failed(.init(name: name, reason: error.localizedDescription))
    }
}

extension WorkoutArchiveReader {
    struct ActivityFile: Sendable {
        let name: String
        let format: WorkoutArchiveActivityFormat
        let bytes: Data
    }

    /// The first activity file of a ZIP in memory, unwrapped.
    func activityFile(inZIP data: Data) throws -> ActivityFile {
        let archive: Archive
        do {
            archive = try Archive(data: data, accessMode: .read)
        } catch {
            throw WorkoutArchiveError.cannotOpenArchive(error.zipFailureDescription)
        }
        var found: (path: String, format: WorkoutArchiveActivityFormat)?
        try forEachFile(in: archive) { path, _ in
            let format = WorkoutArchiveActivityFormat.detect(fromPath: path)
            if found == nil, format != .unsupported { found = (path, format) }
        }
        guard let found else {
            throw WorkoutArchiveError.cannotOpenArchive(coreLocalized("It has no FIT, GPX or TCX file."))
        }
        let limit = Int(policy.maxUncompressedEntryBytes)
        var bytes = try readEntry(
            path: found.path, archive: archive, index: entryIndex(of: archive), maxUncompressed: limit
        )
        if found.format.isGzipWrapped {
            bytes = try GZIPDecoder(
                maxOutputBytes: limit, cancellationCheckStride: policy.cancellationCheckStride
            ).decode(bytes)
        }
        return ActivityFile(name: (found.path as NSString).lastPathComponent, format: found.format, bytes: bytes)
    }
}
