import Foundation
import Testing
@testable import RunPlayCore

/// Session discovery, routing, statuses, identity, and the batch transaction.
@Suite final class FITMultiSessionTests {

    private let tempDir: URL
    private let digest = CryptoKitContentDigest()

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FITMultiSessionTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private func makeService(
        policy: FITMultiSessionImportPolicy = .default
    ) -> FITSessionImportService {
        FITSessionImportService(digest: digest, policy: policy)
    }

    @discardableResult
    private func write(_ data: Data, named name: String = "workout.fit") throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    private func scan(
        _ data: Data,
        named name: String = "workout.fit",
        existing: [RunWorkout] = [],
        policy: FITMultiSessionImportPolicy = .default
    ) async throws -> FITSessionScanResult {
        let url = try write(data, named: name)
        return try await makeService(policy: policy).scanFITFile(
            at: url,
            existingWorkouts: existing.summaries
        )
    }

    // MARK: - Routing

    @Test func testLegacyFileWithNoSessionsRoutesDirect() async throws {
        let result = try await scan(FITMultiSessionFixtureBuilder.legacyNoSessions())
        #expect(result.routing == .direct)
        #expect(result.totalSessionMessageCount == 0)
        #expect(result.candidates.isEmpty, "A legacy file must not open a review sheet")
    }

    @Test func testSingleSessionFileRoutesDirect() async throws {
        let result = try await scan(FITMultiSessionFixtureBuilder.singleRunningSession())
        #expect(result.routing == .direct)
        #expect(result.totalSessionMessageCount == 1)
        #expect(result.candidates.isEmpty)
    }

    @Test func testTwoSessionFileRoutesToReview() async throws {
        let result = try await scan(FITMultiSessionFixtureBuilder.twoSequentialRuns())
        #expect(result.routing == .review)
        #expect(result.candidates.count == 2)
        #expect(result.newRuns.count == 2)
    }

    // MARK: - Discovery

    @Test func testCandidatesFollowFITSourceOrderNotDate() async throws {
        // Second session in source order starts earlier in time.
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<10).map {
                .init(offsetSeconds: 2_000 + UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            } + (0..<10).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: 500_000 + Int32($0) * 2_000)
            },
            sessions: [
                .init(startOffsetSeconds: 2_000, endOffsetSeconds: 2_090),
                .init(startOffsetSeconds: 0, endOffsetSeconds: 90)
            ]
        )
        let result = try await scan(data)
        #expect(result.candidates.map(\.sourceIndex) == [0, 1])
        #expect(
            (result.candidates[0].startDate ?? .distantPast)
                > (result.candidates[1].startDate ?? .distantPast),
            "Display order must be source order, not chronological order"
        )
    }

    /// Cycling stands for every profile sport that is not a run: its GPS
    /// session is unsupported, not an unrecognised sport selected as a run.
    /// `FITSportPolicyTests` pins the class of every sport value.
    @Test func testRunningPlusCyclingMarksCyclingUnsupported() async throws {
        let result = try await scan(FITMultiSessionFixtureBuilder.runningPlus(sport: .cycling))
        #expect(result.candidates.count == 2)
        #expect(result.candidates[0].status == .ready)
        #expect(result.candidates[0].isSelectedByDefault)
        #expect(result.candidates[1].status == .unsupportedSport)
        #expect(!result.candidates[1].isSelectedByDefault)
        #expect(result.candidates[1].sportDescription == "Cycling")
        #expect(result.candidates[1].statusDetail == "Cycling sessions are not supported.")
    }

    @Test func testSeveralUnsupportedSessionsAreAllVisible() async throws {
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<10).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            },
            sessions: [
                .init(startOffsetSeconds: 0, endOffsetSeconds: 90, sport: .cycling),
                .init(startOffsetSeconds: 200, endOffsetSeconds: 290, sport: .swimming),
                .init(startOffsetSeconds: 400, endOffsetSeconds: 490, sport: .rowing)
            ]
        )
        let result = try await scan(data)
        #expect(result.candidates.count == 3, "Every session stays visible for transparency")
        #expect(result.candidates.allSatisfy { $0.status == .unsupportedSport })
        #expect(result.newRuns.isEmpty)
        #expect(result.candidates.map(\.sportDescription) == ["Cycling", "Swimming", "Rowing"])
    }

    @Test func testUnknownSportIsTreatedAsRunningWithAWarning() async throws {
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<10).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            } + (0..<10).map {
                .init(offsetSeconds: 1_000 + UInt32($0 * 10), coordinateStep: 500_000 + Int32($0) * 2_000)
            },
            sessions: [
                .init(startOffsetSeconds: 0, endOffsetSeconds: 90),
                .init(startOffsetSeconds: 1_000, endOffsetSeconds: 1_090, sport: nil)
            ]
        )
        let result = try await scan(data)
        #expect(result.candidates[1].sport == .unknownTreatedAsRunning)
        #expect(result.candidates[1].status == .ready)
        #expect(result.candidates[1].statusDetail != nil)
    }

    @Test func testSessionWithoutGPSIsNotImportable() async throws {
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<10).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            } + (0..<5).map {
                .init(offsetSeconds: 1_000 + UInt32($0 * 10), hasValidCoordinates: false)
            },
            sessions: [
                .init(startOffsetSeconds: 0, endOffsetSeconds: 90),
                .init(startOffsetSeconds: 1_000, endOffsetSeconds: 1_040)
            ]
        )
        let result = try await scan(data)
        #expect(result.candidates[0].status == .ready)
        #expect(result.candidates[1].status == .noGPSRoute)
        #expect(result.candidates[1].gpsRecordCount == 0)
    }

    @Test func testMalformedStartBoundaryIsReported() async throws {
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<10).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            } + (0..<10).map {
                .init(offsetSeconds: 1_000 + UInt32($0 * 10), coordinateStep: 500_000 + Int32($0) * 2_000)
            },
            sessions: [
                .init(startOffsetSeconds: 0, endOffsetSeconds: 90),
                // No start time and an invalid elapsed total.
                .init(
                    startOffsetSeconds: nil,
                    endOffsetSeconds: 1_090,
                    elapsedMillisecondsOverride: 0xFFFF_FFFF
                )
            ]
        )
        let result = try await scan(data)
        #expect(result.candidates[1].status == .invalidBoundaries)
        #expect(!result.candidates[1].isSelectedByDefault)
    }

    @Test func testOverlappingSessionsAreAmbiguousAndNotSelected() async throws {
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<20).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            },
            sessions: [
                .init(startOffsetSeconds: 0, endOffsetSeconds: 150),
                .init(startOffsetSeconds: 100, endOffsetSeconds: 190)
            ]
        )
        let result = try await scan(data)
        #expect(result.candidates[0].status == .ambiguousAttribution)
        #expect(result.candidates[1].status == .ambiguousAttribution)
        #expect(result.newRuns.isEmpty)
        #expect(!result.warnings.isEmpty)
    }

    @Test func testSharedBoundaryRecordIsNotCountedTwice() async throws {
        // Session A ends exactly where session B starts.
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<20).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            },
            sessions: [
                .init(startOffsetSeconds: 0, endOffsetSeconds: 100),
                .init(startOffsetSeconds: 100, endOffsetSeconds: 190)
            ]
        )
        let result = try await scan(data)
        #expect(result.candidates[0].status == .ready)
        #expect(result.candidates[1].status == .ready)
        let total = result.candidates.reduce(0) { $0 + $1.gpsRecordCount }
        #expect(total == 20, "The boundary record must belong to exactly one session")
        #expect(result.candidates[0].gpsRecordCount == 10)
        #expect(result.candidates[1].gpsRecordCount == 10)
    }

    @Test func testTooManySessionsIsRejected() async throws {
        let policy = FITMultiSessionImportPolicy(maxScannedSessions: 3)
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<8).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            },
            sessions: (0..<4).map { index in
                .init(
                    startOffsetSeconds: UInt32(index) * 1_000,
                    endOffsetSeconds: UInt32(index) * 1_000 + 90
                )
            }
        )
        await #expect(throws: FITSessionImportError.tooManySessions(3)) {
            _ = try await scan(data, policy: policy)
        }
    }

    @Test func testNonLocalURLIsRejected() async throws {
        let service = makeService()
        await #expect(throws: FITSessionImportError.notLocalFile) {
            _ = try await service.scanFITFile(
                at: URL(string: "https://example.com/run.fit")!,
                existingWorkouts: []
            )
        }
    }

    @Test func testDirectoryURLIsRejected() async throws {
        let service = makeService()
        let error = await #expect(throws: FITSessionImportError.self) {
            _ = try await service.scanFITFile(at: tempDir, existingWorkouts: [])
        }
        guard case .cannotReadFile = try #require(error) else {
            Issue.record("Expected cannotReadFile, got \(String(describing: error))")
            return
        }
    }

    @Test func testScanCancellationDoesNotSurfaceAsAParseError() async throws {
        let url = try write(FITMultiSessionFixtureBuilder.twoSequentialRuns())
        let service = makeService()
        let task = Task {
            try await service.scanFITFile(at: url, existingWorkouts: [])
        }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    @Test func testExceedsResourceLimitMarksSessionsNotImportable() async throws {
        let result = try await scan(
            FITMultiSessionFixtureBuilder.twoSequentialRuns(),
            policy: FITMultiSessionImportPolicy(maxRecords: 5)
        )
        #expect(result.candidates.count == 2)
        #expect(
            result.candidates.allSatisfy { $0.status == .exceedsResourceLimit },
            "Over-limit containers must mark every session, not leave them Ready"
        )
        #expect(result.newRuns.isEmpty)
    }

    @Test func testContainerTooLargeIsRejected() async throws {
        let url = try write(FITMultiSessionFixtureBuilder.twoSequentialRuns())
        let service = makeService(policy: FITMultiSessionImportPolicy(maxContainerBytes: 16))
        await #expect(throws: FITSessionImportError.containerTooLarge) {
            _ = try await service.scanFITFile(at: url, existingWorkouts: [])
        }
    }

    /// The limit holds for the bytes read, not for the size the file system
    /// states: a pipe states no size.
    @Test func testContainerLimitDoesNotTrustTheStatedSize() async throws {
        let url = tempDir.appendingPathComponent("pipe.fit")
        #expect(mkfifo(url.path, 0o600) == 0)
        Thread.detachNewThread {
            // Opening waits for the reader; the bytes fit the pipe's buffer.
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            try? handle.write(contentsOf: Data(repeating: 0, count: 64))
            try? handle.close()
        }
        let service = makeService(policy: FITMultiSessionImportPolicy(maxContainerBytes: 16))
        await #expect(throws: FITSessionImportError.containerTooLarge) {
            _ = try await service.scanFITFile(at: url, existingWorkouts: [])
        }
    }

    // MARK: - Identity and provenance

    @Test func testRenamingTheFileDoesNotChangeIdentity() async throws {
        let data = FITMultiSessionFixtureBuilder.twoSequentialRuns()
        let original = try await scan(data, named: "morning-run.fit")
        let renamed = try await scan(data, named: "completely-different-name.fit")
        #expect(
            original.candidates.map(\.providerActivityID) == renamed.candidates.map(\.providerActivityID)
        )
        #expect(
            original.candidates[0].displayName != renamed.candidates[0].displayName,
            "The display name follows the filename even though identity does not"
        )
    }

    @Test func testIdenticalSessionMetadataInDifferentContainersDoesNotCollide() {
        var session = FITSessionMessage()
        session.startTime = 1_000
        session.timestamp = 2_000
        session.sport = FITSport.running.rawValue

        let first = FITSessionIdentity.providerActivityID(
            containerSHA256: String(repeating: "a", count: 64),
            sourceIndex: 0,
            session: session,
            digest: digest
        )
        let second = FITSessionIdentity.providerActivityID(
            containerSHA256: String(repeating: "b", count: 64),
            sourceIndex: 0,
            session: session,
            digest: digest
        )
        #expect(first != second)
    }

    @Test func testDisplayNameContainsNoFingerprintOrPath() async throws {
        let result = try await scan(
            FITMultiSessionFixtureBuilder.twoSequentialRuns(),
            named: "run.fit"
        )
        for candidate in result.candidates {
            #expect(!candidate.displayName.contains("fit-session-v1"))
            #expect(!candidate.displayName.contains(tempDir.path))
            #expect(!candidate.displayName.contains("/"))
            #expect(candidate.displayName.hasPrefix("run — "))
        }
    }

    @Test func testDisplayNameFallsBackToOrdinalWithoutADate() async throws {
        // The second session has no start time, no end time and an invalid
        // elapsed total, so its start cannot be resolved.
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<10).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            },
            sessions: [
                .init(startOffsetSeconds: 0, endOffsetSeconds: 90),
                .init(
                    startOffsetSeconds: nil,
                    endOffsetSeconds: nil,
                    elapsedMillisecondsOverride: 0xFFFF_FFFF
                )
            ]
        )
        let result = try await scan(data, named: "run.fit")
        #expect(result.candidates[1].displayName == "run — Run 2")
    }

    @Test func testExistingSessionIsMarkedDuplicate() async throws {
        let data = FITMultiSessionFixtureBuilder.twoSequentialRuns()
        let initial = try await scan(data)
        var alreadyImported = makeStubWorkout()
        alreadyImported.importProvenance = WorkoutImportProvenance(
            provider: .fitMultiSessionFile,
            providerActivityID: initial.candidates[0].providerActivityID,
            sourceContainerSHA256: initial.containerSHA256
        )

        let rescan = try await scan(data, existing: [alreadyImported])
        #expect(rescan.candidates[0].status == .duplicate)
        #expect(
            rescan.candidates[1].status == .ready,
            "A shared container hash must not make siblings duplicates"
        )
    }

    @Test func testMatchingContainerHashAloneDoesNotMarkDuplicates() async throws {
        let data = FITMultiSessionFixtureBuilder.twoSequentialRuns()
        let initial = try await scan(data)
        var other = makeStubWorkout()
        other.importProvenance = WorkoutImportProvenance(
            provider: .fitMultiSessionFile,
            providerActivityID: "fit-session-v1:something-else",
            sourceContainerSHA256: initial.containerSHA256
        )
        let rescan = try await scan(data, existing: [other])
        #expect(rescan.newRuns.count == 2)
    }

    @Test func testDuplicateRequiresFitMultiSessionProvider() async throws {
        let data = FITMultiSessionFixtureBuilder.twoSequentialRuns()
        let initial = try await scan(data)
        var singleFileWithMatchingID = makeStubWorkout()
        // Same activity ID under a different provider must not count as a
        // multi-session exact duplicate.
        singleFileWithMatchingID.importProvenance = WorkoutImportProvenance(
            provider: .singleFile,
            providerActivityID: initial.candidates[0].providerActivityID,
            sourceContainerSHA256: initial.containerSHA256
        )

        let rescan = try await scan(data, existing: [singleFileWithMatchingID])
        #expect(
            rescan.candidates[0].status == .ready,
            "Duplicate detection requires provider .fitMultiSessionFile"
        )
        #expect(rescan.candidates[1].status == .ready)
    }

    // MARK: - Batch transaction

    @Test func testTwoValidSessionsCommitTogether() async throws {
        let (report, store) = try await runImport(
            data: FITMultiSessionFixtureBuilder.twoSequentialRuns()
        )
        #expect(report.importedCount == 2)
        #expect(!report.commitFailed)
        #expect(!report.wasCancelled)

        let state = try store.savedState()
        #expect(state.workoutIDs.count == 2)
        #expect(
            state.workoutIDs == report.importedWorkoutIDs,
            "Library order follows FIT source order"
        )
        #expect(state.selectedWorkoutID == report.selectedWorkoutID)

        // The selected workout is the one with the newest start date.
        let workouts = try report.importedWorkoutIDs.map { try store.loadWorkout(id: $0) }
        let newest = workouts.max {
            ($0.metadata.startDate ?? .distantPast) < ($1.metadata.startDate ?? .distantPast)
        }
        #expect(report.selectedWorkoutID != nil)
        #expect(report.selectedWorkoutID == newest?.id)
    }

    @Test func testValidSiblingCommitsWhenAnotherSessionHasNoGPS() async throws {
        // Session 2 has no GPS, so it is not a new run; session 1 still commits.
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<10).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            } + (0..<5).map {
                .init(offsetSeconds: 1_000 + UInt32($0 * 10), hasValidCoordinates: false)
            },
            sessions: [
                .init(startOffsetSeconds: 0, endOffsetSeconds: 90),
                .init(startOffsetSeconds: 1_000, endOffsetSeconds: 1_040)
            ]
        )
        #expect(try await scan(data).counts == WorkoutBatchScanCounts(newCount: 1, unreadableCount: 1))
        let (report, store) = try await runImport(data: data)
        #expect(report.importedCount == 1)
        #expect(report.failures.isEmpty)
        #expect(try store.savedState().workoutIDs.count == 1)
    }

    /// The file changes after the scan, so no scanned session is in it: each
    /// one fails, nothing is staged, and the batch rolls back.
    @Test func testZeroStagedWorkoutsRollBackAndSaveNothing() async throws {
        let url = try write(FITMultiSessionFixtureBuilder.twoSequentialRuns())
        let service = makeService()
        let scanResult = try await service.scanFITFile(at: url, existingWorkouts: [])
        try write(FITMultiSessionFixtureBuilder.runningPlus(sport: .cycling))
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib"))
        let storeActor = WorkoutLibraryStoreActor(store: store)

        let report = try await service.importNewRuns(
            of: scanResult, from: url, existingWorkouts: [], storeActor: storeActor
        )

        #expect(report.importedCount == 0)
        #expect(report.failures.count == 2)
        #expect(!report.commitFailed)
        #expect(try store.loadState() == nil)
        let hasActiveBatch = await storeActor.hasActiveBatch
        #expect(!hasActiveBatch)
    }

    @Test func testDuplicateIsSkippedWhileValidSiblingCommits() async throws {
        let data = FITMultiSessionFixtureBuilder.twoSequentialRuns()
        let url = try write(data)
        let service = makeService()
        let scanResult = try await service.scanFITFile(at: url, existingWorkouts: [])

        var alreadyImported = makeStubWorkout()
        alreadyImported.importProvenance = WorkoutImportProvenance(
            provider: .fitMultiSessionFile,
            providerActivityID: scanResult.candidates[0].providerActivityID
        )

        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib"))
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let report = try await service.importNewRuns(
            of: scanResult,
            from: url,
            existingWorkouts: [alreadyImported].summaries,
            storeActor: storeActor
        )

        #expect(report.importedCount == 1)
        #expect(report.skippedCount == 1)
        #expect(report.failures.isEmpty)
    }

    @Test func testCommitFailureLeavesNothingImported() async throws {
        let data = FITMultiSessionFixtureBuilder.twoSequentialRuns()
        let url = try write(data)
        let service = makeService()
        let scanResult = try await service.scanFITFile(at: url, existingWorkouts: [])

        let backing = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib"))
        let failing = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib")) {
            throw WorkoutLibraryError.writeFailed("Injected save failure")
        }
        let storeActor = WorkoutLibraryStoreActor(store: failing)

        let report = try await service.importNewRuns(
            of: scanResult, from: url, existingWorkouts: [], storeActor: storeActor
        )

        #expect(report.commitFailed)
        #expect(report.errorMessage != nil)
        #expect(
            report.importedWorkoutIDs.isEmpty,
            "A staged session whose commit failed must not be reported as imported"
        )
        #expect(report.selectedWorkoutID == nil)
        #expect(report.failures.isEmpty)
        #expect(try backing.loadState() == nil)
        let hasActiveBatch = await storeActor.hasActiveBatch
        #expect(!hasActiveBatch)
    }

    @Test func testCancellationBeforeStagingImportsNothing() async throws {
        let data = FITMultiSessionFixtureBuilder.twoSequentialRuns()
        let url = try write(data)
        let service = makeService()
        let scanResult = try await service.scanFITFile(at: url, existingWorkouts: [])
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib"))
        let storeActor = WorkoutLibraryStoreActor(store: store)

        // Cancel at the first progress report, which arrives before the first
        // session is read.
        let report = try await Task {
            try await service.importNewRuns(
                of: scanResult, from: url, existingWorkouts: [], storeActor: storeActor
            ) { progress in
                if progress.completedCount == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }.value

        #expect(report.wasCancelled, "Cancellation must be a structured result, not an error")
        #expect(report.importedCount == 0)
        #expect(try store.loadState() == nil)
        let hasActiveBatch = await storeActor.hasActiveBatch
        #expect(!hasActiveBatch)
    }

    @Test func testCancellationAfterStagingRollsBackAndCommitsNothing() async throws {
        let data = FITMultiSessionFixtureBuilder.twoSequentialRuns()
        let url = try write(data)
        let service = makeService()
        let scanResult = try await service.scanFITFile(at: url, existingWorkouts: [])
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib"))
        let storeActor = WorkoutLibraryStoreActor(store: store)

        // Cancel at the progress report of the second session, which arrives
        // after the first workout is staged.
        let report = try await Task {
            try await service.importNewRuns(
                of: scanResult, from: url, existingWorkouts: [], storeActor: storeActor
            ) { progress in
                if progress.completedCount == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }.value

        #expect(report.wasCancelled)
        #expect(report.importedCount == 0, "No workout may be imported after cancellation")
        #expect(try store.loadState() == nil)
        let hasActiveBatch = await storeActor.hasActiveBatch
        #expect(!hasActiveBatch)
    }

    /// The last session is a duplicate, so nothing is staged after the cancel:
    /// the import stops between the last staged workout and the commit.
    @Test func testCancellationBeforeCommitIsStructuredCancelNotCommitFailure() async throws {
        let data = FITMultiSessionFixtureBuilder.twoSequentialRuns()
        let url = try write(data)
        let service = makeService()
        let scanResult = try await service.scanFITFile(at: url, existingWorkouts: [])
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib-commit-cancel"))
        let storeActor = WorkoutLibraryStoreActor(store: store)
        var alreadyImported = makeStubWorkout()
        alreadyImported.importProvenance = WorkoutImportProvenance(
            provider: .fitMultiSessionFile,
            providerActivityID: scanResult.candidates[1].providerActivityID
        )

        let report = try await Task {
            try await service.importNewRuns(
                of: scanResult, from: url, existingWorkouts: [alreadyImported].summaries, storeActor: storeActor
            ) { progress in
                if progress.completedCount == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }.value

        #expect(report.wasCancelled, "Cancel before the commit must be wasCancelled, not commitFailed")
        #expect(!report.commitFailed)
        #expect(report.skippedCount == 1, "the import went past the last session")
        #expect(report.importedCount == 0)
        #expect(try store.loadState() == nil)
        let hasActiveBatch = await storeActor.hasActiveBatch
        #expect(!hasActiveBatch)
    }

    // MARK: - Imported workout construction

    @Test func testImportedSessionsCarryDistinctRoutesAndCorrectProvenance() async throws {
        let (report, store) = try await runImport(
            data: FITMultiSessionFixtureBuilder.twoSequentialRuns()
        )
        #expect(report.importedCount == 2)
        let workouts = try report.importedWorkoutIDs.map { try store.loadWorkout(id: $0) }

        for workout in workouts {
            #expect(workout.source == .fit)
            #expect(workout.metadata.activityType == "running")
            #expect(workout.routePoints.count == 10)

            let provenance = try #require(workout.importProvenance)
            #expect(provenance.provider == .fitMultiSessionFile)
            #expect(provenance.sourceContainerSHA256 != nil)
            #expect(
                provenance.contentSHA256 == nil,
                "Siblings must not share a per-activity content hash"
            )
            #expect(provenance.originalFilename == "workout.fit")
            #expect(!(provenance.originalFilename?.contains("/") ?? false))
        }

        // No route point crosses the session boundary.
        let firstLatitudes = Set(workouts[0].routePoints.map(\.latitude))
        let secondLatitudes = Set(workouts[1].routePoints.map(\.latitude))
        #expect(firstLatitudes.isDisjoint(with: secondLatitudes))
    }

    @Test func testTimerEventsDoNotSplitTheSiblingSession() async throws {
        // A pause/resume pair inside session 1 only.
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<10).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            } + (0..<10).map {
                .init(offsetSeconds: 1_000 + UInt32($0 * 10), coordinateStep: 500_000 + Int32($0) * 2_000)
            },
            events: [
                .init(offsetSeconds: 0, timerEventType: 0),
                .init(offsetSeconds: 40, timerEventType: 1),
                .init(offsetSeconds: 60, timerEventType: 0),
                .init(offsetSeconds: 90, timerEventType: 4)
            ],
            sessions: [
                .init(startOffsetSeconds: 0, endOffsetSeconds: 90),
                .init(startOffsetSeconds: 1_000, endOffsetSeconds: 1_090)
            ]
        )
        let (report, store) = try await runImport(data: data)
        #expect(report.importedCount == 2)
        let workouts = try report.importedWorkoutIDs.map { try store.loadWorkout(id: $0) }

        let firstSegments = Set(workouts[0].routePoints.map(\.routeSegmentIndex))
        let secondSegments = Set(workouts[1].routePoints.map(\.routeSegmentIndex))
        #expect(firstSegments.count > 1, "Session 1 is split by its own timer events")
        #expect(secondSegments.count == 1, "Session 2 has no timer events of its own")
    }

    @Test func testLapsAreScopedToTheirOwnSession() async throws {
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<10).map {
                .init(offsetSeconds: UInt32($0 * 10), coordinateStep: Int32($0) * 2_000)
            } + (0..<10).map {
                .init(offsetSeconds: 1_000 + UInt32($0 * 10), coordinateStep: 500_000 + Int32($0) * 2_000)
            },
            laps: [
                .init(messageIndex: 0, startOffsetSeconds: 0, endOffsetSeconds: 40, elapsedSeconds: 40),
                .init(messageIndex: 1, startOffsetSeconds: 40, endOffsetSeconds: 90, elapsedSeconds: 50),
                .init(
                    messageIndex: 2,
                    startOffsetSeconds: 1_000,
                    endOffsetSeconds: 1_090,
                    elapsedSeconds: 90
                )
            ],
            sessions: [
                .init(startOffsetSeconds: 0, endOffsetSeconds: 90, firstLapIndex: 0, numberOfLaps: 2),
                .init(
                    startOffsetSeconds: 1_000,
                    endOffsetSeconds: 1_090,
                    firstLapIndex: 2,
                    numberOfLaps: 1
                )
            ]
        )
        let scanResult = try await scan(data)
        #expect(scanResult.candidates[0].recordedLapCount == 2)
        #expect(scanResult.candidates[1].recordedLapCount == 1)

        let (report, store) = try await runImport(data: data)
        let workouts = try report.importedWorkoutIDs.map { try store.loadWorkout(id: $0) }
        #expect(workouts[0].recordedLaps.count == 2)
        #expect(workouts[1].recordedLaps.count == 1)
    }

    // MARK: - Test support

    private func makeStubWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = (0..<3).map { index in
            RoutePoint(
                timestamp: start.addingTimeInterval(Double(index)),
                latitude: 37 + Double(index) * 0.0001,
                longitude: -122,
                distanceFromStartMeters: Double(index) * 10,
                elapsedSeconds: Double(index)
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Existing", startDate: start),
            source: .fit,
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 20, totalElapsedSeconds: 2)
        )
    }

    private func runImport(
        data: Data
    ) async throws -> (WorkoutBatchImportReport, SwiftDataWorkoutLibraryStore) {
        let url = try write(data)
        let service = makeService()
        let scanResult = try await service.scanFITFile(at: url, existingWorkouts: [])
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib"))
        let report = try await service.importNewRuns(
            of: scanResult,
            from: url,
            existingWorkouts: [],
            storeActor: WorkoutLibraryStoreActor(store: store)
        )
        return (report, store)
    }
}
