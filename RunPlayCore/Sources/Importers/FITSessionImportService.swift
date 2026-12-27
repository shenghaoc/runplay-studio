import Foundation

/// Actor that owns multi-session FIT scanning and batch import.
///
/// Never runs on the main actor. Parses the container **once per phase** and
/// decodes every selected session from that single `FITDecodedFile`; the review
/// sheet holds only lightweight descriptors while it is open.
///
/// Ordinary one-session FIT, GPX, TCX and JSON files import through
/// `WorkoutImportServicing.importWorkout`, which returns exactly one workout.
public actor FITSessionImportService {

    public let policy: FITMultiSessionImportPolicy
    private let digest: any ContentDigesting

    public init(
        digest: any ContentDigesting,
        policy: FITMultiSessionImportPolicy = .default
    ) {
        self.digest = digest
        self.policy = policy
    }

    // MARK: - Scan

    public func scanFITFile(
        at url: URL,
        existingWorkouts: [WorkoutSummary]
    ) async throws -> FITSessionScanResult {
        try Task.checkCancellation()

        let data = try readContainer(at: url)
        let containerSHA256 = digest.sha256Hex(of: data)
        let fileName = url.lastPathComponent

        try Task.checkCancellation()

        let decodedFile = try parseContainer(data)

        // Zero or one session message keeps the single-workout path.
        // A legacy sessionless FIT file must never open a review sheet.
        guard decodedFile.sessions.count > 1 else {
            return FITSessionScanResult(
                routing: .direct,
                fileName: fileName,
                containerSHA256: containerSHA256,
                totalSessionMessageCount: decodedFile.sessions.count
            )
        }

        guard decodedFile.sessions.count <= policy.maxScannedSessions else {
            throw FITSessionImportError.tooManySessions(policy.maxScannedSessions)
        }

        let index = try FITSessionMessageIndex.build(
            decodedFile: decodedFile,
            cancellationCheckStride: policy.cancellationCheckStride
        )
        var result = try makeScanResult(
            index: index,
            containerSHA256: containerSHA256,
            fileName: fileName,
            existingWorkouts: existingWorkouts
        )
        result.routing = .review

        return result
    }

    // MARK: - Import

    /// Imports the new runs of a scan, each as its own workout, in one staged
    /// transaction.
    ///
    /// `elevationCorrection`, when present, corrects each session's elevation
    /// before it is staged; a failed correction never fails the session.
    public func importNewRuns(
        of scan: FITSessionScanResult,
        from url: URL,
        existingWorkouts: [WorkoutSummary],
        storeActor: WorkoutLibraryStoreActor,
        elevationCorrection: DEMImportElevationCorrection? = nil,
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void = { _ in }
    ) async throws -> WorkoutBatchImportReport {
        try Task.checkCancellation()

        // Reopen and reparse once. The review does not hold the decoded
        // container open while the user decides.
        let data = try readContainer(at: url)
        let containerSHA256 = digest.sha256Hex(of: data)
        let index = try FITSessionMessageIndex.build(
            decodedFile: try parseContainer(data),
            cancellationCheckStride: policy.cancellationCheckStride
        )

        // Classify the file as it is now, so a container that changed since
        // the review imports nothing stale.
        var liveByID: [String: FITSessionDescriptor] = [:]
        for candidate in try makeScanResult(
            index: index,
            containerSHA256: containerSHA256,
            fileName: url.lastPathComponent,
            existingWorkouts: existingWorkouts
        ).candidates {
            liveByID[candidate.providerActivityID] = candidate
        }

        let selected = scan.newRuns
        var stagedIDs = Set<String>()
        let fileName = url.lastPathComponent
        return try await WorkoutBatchImport.run(
            count: selected.count,
            unreadableInScanCount: scan.counts.unreadableCount,
            into: storeActor,
            elevationCorrection: elevationCorrection,
            progress: progress,
            read: { position -> WorkoutBatchRead<FITSessionDescriptor> in
                let candidate = selected[position]
                guard let live = liveByID[candidate.providerActivityID] else {
                    return .item(.failed(.init(
                        name: candidate.displayName,
                        reason: coreLocalized("This session is no longer present in the file.")
                    )))
                }
                guard live.status == .ready else {
                    return .item(live.status == .duplicate ? .skipped : .failed(.init(
                        name: live.displayName,
                        reason: live.statusDetail ?? live.status.userFacingSummary
                    )))
                }
                // Never stage two workouts with the same provider identity.
                guard stagedIDs.insert(live.providerActivityID).inserted else { return .item(.skipped) }
                return .parse(live)
            },
            parse: { live in
                let provenance = WorkoutImportProvenance(
                    provider: .fitMultiSessionFile,
                    providerActivityID: live.providerActivityID,
                    // Every sibling shares the container, so a whole-file hash
                    // here would make them look like the same activity.
                    contentSHA256: nil,
                    originalFilename: fileName,
                    sourceContainerSHA256: containerSHA256
                )
                do {
                    return .workout(try FITImporter().buildSession(
                        index: index,
                        sessionIndex: live.sourceIndex,
                        suggestedName: live.displayName,
                        provenance: provenance
                    ))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    return .failed(.init(name: live.displayName, reason: error.localizedDescription))
                }
            }
        )
    }

    // MARK: - Candidate construction

    /// Build descriptors for every session in the container, in source order.
    ///
    /// Shared by scan and import so a candidate can never be classified one way
    /// during review and another way during import.
    func makeScanResult(
        index: FITSessionMessageIndex,
        containerSHA256: String,
        fileName: String,
        existingWorkouts: [WorkoutSummary]
    ) throws -> FITSessionScanResult {
        let decodedFile = index.decodedFile
        let sessions = decodedFile.sessions
        let baseName = (fileName as NSString).deletingPathExtension

        var existingSessionIDs = Set<String>()
        for workout in existingWorkouts {
            guard let provenance = workout.importProvenance,
                  provenance.provider == .fitMultiSessionFile,
                  let id = provenance.providerActivityID
            else {
                continue
            }
            existingSessionIDs.insert(id)
        }

        let overLimit = decodedFile.records.count > policy.maxRecords
            || decodedFile.events.count > policy.maxEvents
            || decodedFile.laps.count > policy.maxLaps

        var candidates: [FITSessionDescriptor] = []
        candidates.reserveCapacity(sessions.count)
        var seenIDs = Set<String>()
        var warnings: [String] = []

        for sourceIndex in sessions.indices {
            if sourceIndex % policy.cancellationCheckStride == 0 {
                try Task.checkCancellation()
            }
            let session = sessions[sourceIndex]
            let classification = FITSportPolicy.classify(session: session)
            let range = index.prepared.range(at: sourceIndex)
            let boundaryProblem = index.prepared.problem(at: sourceIndex)
            let isAmbiguous = index.prepared.ambiguousIndexes.contains(sourceIndex)
            let gpsRecordCount = index.gpsRecordCount(for: sourceIndex)
            let lapCount = index.lapCount(for: sourceIndex)

            let providerActivityID = FITSessionIdentity.providerActivityID(
                containerSHA256: containerSHA256,
                sourceIndex: sourceIndex,
                session: session,
                digest: digest
            )
            let isUniqueWithinFile = seenIDs.insert(providerActivityID).inserted

            let startDate = range.map { FITParser.timestampToDate($0.start) }
                ?? FITParser.timestampIfValid(session.startTime).map(FITParser.timestampToDate)
            let endDate = range.map { FITParser.timestampToDate($0.end) }
                ?? FITParser.timestampIfValid(session.timestamp).map(FITParser.timestampToDate)

            let classified = FITSessionCandidateClassifier.classify(
                sport: classification,
                sportDisplayName: FITSportPolicy.displayName(sport: session.sport),
                isUniqueWithinFile: isUniqueWithinFile,
                isExistingInLibrary: existingSessionIDs.contains(providerActivityID),
                boundaryProblem: boundaryProblem,
                isAmbiguous: isAmbiguous,
                overLimit: overLimit,
                gpsRecordCount: gpsRecordCount
            )
            let status = classified.status
            let detail = classified.detail

            candidates.append(FITSessionDescriptor(
                sourceIndex: sourceIndex,
                startDate: startDate,
                endDate: endDate,
                sport: classification,
                sportDescription: FITSportPolicy.displayName(sport: session.sport),
                subSportDescription: FITSportPolicy.subSportDescription(subSport: session.subSport),
                elapsedSeconds: scaledSeconds(session.totalElapsedTime),
                timerSeconds: scaledSeconds(session.totalTimerTime),
                reportedDistanceMeters: session.totalDistance.flatMap {
                    $0 == FITParser.invalidUint32 ? nil : FITParser.scaledDistanceToMeters($0)
                },
                gpsRecordCount: gpsRecordCount,
                recordedLapCount: lapCount,
                status: status,
                statusDetail: detail,
                isSelectedByDefault: status.isImportableByDefault,
                providerActivityID: providerActivityID,
                displayName: displayName(
                    baseName: baseName,
                    startDate: startDate,
                    sourceIndex: sourceIndex
                )
            ))
        }

        let unattributed = index.unattributedRecordCount()
        if unattributed > 0 {
            warnings.append(
                coreLocalized("\(unattributed) records could not be attributed to any session and were excluded.")
            )
        }
        if !index.prepared.ambiguousIndexes.isEmpty {
            warnings.append(
                coreLocalized("\(index.prepared.ambiguousIndexes.count) sessions overlap in time and cannot be separated reliably.")
            )
        }

        return FITSessionScanResult(
            routing: .review,
            fileName: fileName,
            containerSHA256: containerSHA256,
            totalSessionMessageCount: sessions.count,
            candidates: candidates,
            warnings: warnings
        )
    }

    // MARK: - Helpers

    private func readContainer(at url: URL) throws -> Data {
        // Local files only: no HTTP, remote schemes, string paths, or directories.
        guard url.isFileURL else {
            throw FITSessionImportError.notLocalFile
        }
        // Resolving symlinks first matches fileExists(atPath:isDirectory:), which
        // follows a link to its target; a URL's resource values describe the link.
        let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey])
        guard FileManager.default.fileExists(atPath: url.path), target?.isDirectory == false
        else {
            throw FITSessionImportError.cannotReadFile(coreLocalized("The file could not be found."))
        }
        // One byte past the limit proves the file is too large; the declared
        // size is not trusted.
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: policy.maxContainerBytes + 1) ?? Data()
        } catch {
            throw FITSessionImportError.cannotReadFile(error.localizedDescription)
        }
        guard data.count <= policy.maxContainerBytes else {
            throw FITSessionImportError.containerTooLarge
        }
        return data
    }

    private func parseContainer(_ data: Data) throws -> FITDecodedFile {
        do {
            return try FITParser.parse(data: data, isCancelled: { Task.isCancelled })
        } catch let error as FITError {
            throw WorkoutImportError.parsingError(error.localizedDescription)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw WorkoutImportError.parsingError(error.localizedDescription)
        }
    }

    private func scaledSeconds(_ milliseconds: UInt32?) -> Double? {
        guard let milliseconds, milliseconds != FITParser.invalidUint32 else { return nil }
        return Double(milliseconds) / 1_000
    }

    /// Concise candidate name. Never contains a UUID, a provider fingerprint,
    /// an absolute path, or a raw FIT field value.
    private func displayName(baseName: String, startDate: Date?, sourceIndex: Int) -> String {
        let prefix = baseName.isEmpty ? coreLocalized("FIT file") : baseName
        let suffix: String
        if let startDate {
            suffix = Self.candidateDateFormatter.string(from: startDate)
        } else {
            suffix = coreLocalized("Run \(sourceIndex + 1)")
        }
        return policy.clampDisplayName("\(prefix) — \(suffix)")
    }

    /// Fixed-locale formatter: candidate names are stable across locales and
    /// are never used as identity input.
    private static let candidateDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"  // l10n-exempt: fixed POSIX pattern
        return formatter
    }()
}
