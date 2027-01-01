import Foundation

// MARK: - Errors

enum AppleHealthImportError: Error, LocalizedError, Equatable, Sendable {
    case notALocalFile

    var errorDescription: String? {
        coreLocalized("Only local files can be imported. Choose an export.zip saved on this Mac.")
    }
}

// MARK: - What a scan offers

extension AppleHealthArchiveScanResult {
    /// The candidates an import adds, in the export's order.
    public var newRuns: [AppleHealthWorkoutCandidate] {
        candidates.filter { $0.status == .ready }
    }

    public var counts: WorkoutBatchScanCounts {
        WorkoutBatchScanCounts(
            newCount: newRuns.count,
            alreadyImportedCount: candidates.count { $0.status == .duplicate },
            possibleDuplicateCount: candidates.count { $0.status == .possibleDuplicate },
            unreadableCount: droppedWorkoutCount
        )
    }
}

// MARK: - Service

/// Turns the new runs of an Apple Health scan into library workouts.
///
/// Persistence goes through `WorkoutBatchImport`, so an import that is
/// cancelled or that fails part-way leaves the library exactly as it was.
///
/// The routes themselves are read by `AppleHealthArchiveService`, which is the
/// only thing that reads the ZIP's entries.
public actor AppleHealthImportService {

    private let archiveService: AppleHealthArchiveService

    public init(archiveService: AppleHealthArchiveService) {
        self.archiveService = archiveService
    }

    /// Import the new runs of one scan, in the export's order.
    ///
    /// - Parameters:
    ///   - existingWorkouts: the library as it stands. A candidate whose window
    ///     exactly matches a run in here is skipped, which is what makes
    ///     importing the same export twice add nothing.
    public func importNewRuns(
        of scan: AppleHealthArchiveScanResult,
        archiveAt archiveURL: URL,
        existingWorkouts: [WorkoutSummary] = [],
        storeActor: WorkoutLibraryStoreActor,
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void = { _ in }
    ) async throws -> WorkoutBatchImportReport {
        guard archiveURL.isFileURL else { throw AppleHealthImportError.notALocalFile }
        try Task.checkCancellation()

        let candidates = scan.newRuns
        let libraryWindows = AppleHealthLibraryRunWindow.windows(for: existingWorkouts)
        let archiveService = archiveService
        let routeSizes = (try? await archiveService.routeSizes(
            forArchivePaths: candidates.map(\.routeArchivePath), archiveAt: archiveURL
        )) ?? []
        return try await WorkoutBatchImport.run(
            count: candidates.count,
            unreadableInScanCount: scan.counts.unreadableCount,
            parseWindow: OrderedConcurrentWork.maxConcurrentItems,
            into: storeActor,
            // An Apple Health run keeps the elevation of its route file.
            elevationCorrection: nil,
            progress: progress,
            read: { index -> WorkoutBatchRead<AppleHealthWorkoutCandidate> in
                // By window, because the export carries no identifier of a
                // workout: the same export read twice gives the same windows.
                Self.windowMatchesLibrary(candidates[index].window, libraryWindows)
                    ? .item(.skipped)
                    : .parse(candidates[index], byteCount: routeSizes.isEmpty ? 0 : routeSizes[index])
            },
            parse: { candidate in
                do {
                    return try await Self.buildWorkout(for: candidate, archiveAt: archiveURL, from: archiveService)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    return .failed(.init(name: Self.name(of: candidate), reason: error.localizedDescription))
                }
            }
        )
    }

    /// The start of the run, which names it in a report.
    private static func name(of candidate: AppleHealthWorkoutCandidate) -> String {
        Date(timeIntervalSince1970: TimeInterval(candidate.window.startSeconds))
            .formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: - Building one workout

    private static func buildWorkout(
        for candidate: AppleHealthWorkoutCandidate,
        archiveAt archiveURL: URL,
        from archiveService: AppleHealthArchiveService
    ) async throws -> WorkoutBatchItem {
        guard let routePath = candidate.routeArchivePath else {
            return .workout(routeLessWorkout(for: candidate), withoutRoute: true)
        }

        do {
            let gpx = try await archiveService.routeGPXData(
                forArchivePath: routePath,
                archiveAt: archiveURL,
                isCancelled: { Task.isCancelled }
            )
            return try routedWorkout(for: candidate, gpx: gpx)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The candidate named a route the archive cannot give us. A
            // workout whose route is missing is still a run the user did, so
            // it is imported from the export's own totals.
            return .workout(routeLessWorkout(for: candidate), withoutRoute: true)
        }
    }

    /// A workout built from the export's own numbers, with no coordinates.
    ///
    /// The distance is the export's reported total and says so, because nothing
    /// here measured it; the duration is the window the export gave the workout.
    ///
    /// Only those two reported totals go in. The analyzer's route-less path
    /// turns them into the summary — active and moving time, pace and
    /// `.sourceReported` provenance — and adds average and maximum heart rate
    /// from the workout's single heart-rate accessor, so no part of the summary
    /// is built by hand here.
    private static func routeLessWorkout(
        for candidate: AppleHealthWorkoutCandidate
    ) -> RunWorkout {
        let elapsed = Double(max(0, candidate.window.endSeconds - candidate.window.startSeconds))

        var reported = RunSummary()
        reported.totalDistanceMeters = max(0, candidate.sourceDistanceMeters ?? 0)
        reported.totalElapsedSeconds = elapsed

        var workout = RunWorkout(
            metadata: Self.metadata(for: candidate),
            source: .healthKit,
            routePoints: [],
            summary: reported,
            importProvenance: Self.provenance(for: candidate, contentSHA256: nil),
            heartRateSeries: Self.heartRateSeries(for: candidate, routePoints: [])
        )
        WorkoutAnalyzer().analyze(&workout)
        return workout
    }

    /// A workout built from the GPX file the export names.
    ///
    /// Parsing goes through the ordinary GPX importer, so the geometry, splits
    /// and distance come from the same code every other GPX import uses. The
    /// route is judged against this workout's window before its metadata is
    /// replaced. Shared file references are therefore judged independently.
    private static func routedWorkout(
        for candidate: AppleHealthWorkoutCandidate,
        gpx: Data
    ) throws -> WorkoutBatchItem {
        let filename = candidate.routeArchivePath.map { ($0 as NSString).lastPathComponent }
        let input = WorkoutImportInput(
            data: gpx,
            fileExtension: "gpx",
            suggestedName: filename ?? "route.gpx",
            provenance: provenance(
                for: candidate,
                contentSHA256: ContentHasher.sha256Hex(of: gpx),
                originalFilename: filename
            )
        )

        var workout = try WorkoutImporterFactory.importWorkout(from: input)
        var wasTrimmed = false
        switch AppleHealthRouteWindowPolicy.decision(for: workout.routePoints, window: candidate.window) {
        case .keep:
            break // The ordinary GPX route is kept; see the analysis below.
        case .mismatch:
            return .workout(routeLessWorkout(for: candidate), withoutRoute: true)
        case .trim(let range):
            workout.routePoints = Array(workout.routePoints[range])
            // The new first point has no preceding interval in this route.
            workout.routePoints[0].speedMetersPerSecond = nil
            workout.routePoints[0].paceSecondsPerKilometer = nil
            wasTrimmed = true
        }
        workout.source = .healthKit
        workout.metadata = metadata(for: candidate)
        workout.heartRateSeries = heartRateSeries(
            for: candidate,
            routePoints: workout.routePoints
        )

        // The GPX file holds no heart rate, so the importer's own analysis built
        // this summary without any. Analyse again now that the series is
        // attached, and the summary reads it through the analyzer's single
        // heart-rate accessor. A trimmed route needs its
        // geometry analysed again anyway. A kept route is analysed again only
        // when there is heart rate to add, so one without any stays exactly
        // what the ordinary GPX import produced.
        if wasTrimmed {
            try WorkoutAnalyzer().normalizeAndAnalyze(
                &workout, distancePolicy: .computeFromCoordinates, isCancelled: { Task.isCancelled }
            )
        } else if workout.heartRateSeries != nil {
            WorkoutAnalyzer().analyze(&workout)
            try Task.checkCancellation()
        }
        return .workout(workout)
    }

    private static func metadata(for candidate: AppleHealthWorkoutCandidate) -> WorkoutMetadata {
        WorkoutMetadata(
            // No name: the export gives the workout no title, and the library's
            // own display rule falls back to the run's date, which is what a
            // route-less run and a routed one should both show.
            startDate: Date(timeIntervalSince1970: TimeInterval(candidate.window.startSeconds)),
            endDate: Date(timeIntervalSince1970: TimeInterval(candidate.window.endSeconds)),
            recordedUTCOffsetSeconds: candidate.window.utcOffsetSeconds
        )
    }

    private static func provenance(
        for candidate: AppleHealthWorkoutCandidate,
        contentSHA256: String?,
        originalFilename: String? = nil
    ) -> WorkoutImportProvenance {
        WorkoutImportProvenance(
            provider: .appleHealthExport,
            // The export has no per-workout identifier to quote, so this records
            // the importer's own content-derived candidate identity instead.
            providerActivityID: candidate.id,
            contentSHA256: contentSHA256,
            originalFilename: originalFilename
        )
    }

    /// The candidate's joined heart rate, in the standalone-series shape.
    ///
    /// Produced only when the route carries no heart rate of its own. That is
    /// the single-source invariant `RunWorkout` enforces whenever
    /// `heartRateSeries` is set, so this check only saves building a series the
    /// assignment would drop.
    ///
    /// `segmentIndex` stays 0: an Apple Health workout window is one continuous
    /// recording, and this layer has nothing that could identify a pause inside
    /// it, so inventing a second segment would be a guess.
    private static func heartRateSeries(
        for candidate: AppleHealthWorkoutCandidate,
        routePoints: [RoutePoint]
    ) -> [HeartRateSample]? {
        guard !candidate.heartRate.isEmpty else { return nil }
        let routeCarriesHeartRate = routePoints.contains { point in
            point.heartRateBPM.map(MetricValidation.isValidHeartRate) ?? false
        }
        guard !routeCarriesHeartRate else { return nil }

        // On the clock the route is analysed, charted and replayed on: a routed
        // workout's elapsed time starts at its first route point, which can come
        // before or after the workout's own start, and a route-less workout's
        // starts at that start. A reading that began before the origin lands at
        // a negative offset; `RunWorkout`'s series normalization clamps those
        // monotonically.
        let origin = routePoints.first?.timestamp.timeIntervalSince1970
            ?? TimeInterval(candidate.window.startSeconds)
        return candidate.heartRate.map { reading in
            HeartRateSample(
                elapsedSeconds: TimeInterval(reading.startSeconds) - origin,
                heartRateBPM: reading.beatsPerMinute,
                segmentIndex: 0
            )
        }
    }

    // MARK: - Selection

    /// Whether a candidate's window is exactly a run the library already has.
    ///
    /// Exact, not overlapping: the import must not skip a genuinely different
    /// run that merely shares some minutes with one already stored. The scan
    /// marks an overlap as a possible duplicate, which is not imported.
    private static func windowMatchesLibrary(
        _ window: AppleHealthWorkoutWindow,
        _ libraryWindows: [AppleHealthLibraryRunWindow]
    ) -> Bool {
        libraryWindows.contains { run in
            run.startSeconds == window.startSeconds && run.endSeconds == window.endSeconds
        }
    }
}
