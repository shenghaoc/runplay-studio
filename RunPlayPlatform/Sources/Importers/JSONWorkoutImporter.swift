import Foundation
import RunPlayCore

/// Imports workouts from JSON files.
///
/// Expected JSON structure:
/// ```json
/// {
///   "metadata": { "name": "...", "activityType": "running", ... },
///   "source": "json",
///   "routePoints": [ { "timestamp": "...", "latitude": ..., ... } ]
/// }
/// ```
public struct JSONWorkoutImporter: WorkoutImporting {

    public init() {}
    public var supportedExtensions: [String] { ["json"] }

    public func importWorkout(from url: URL) throws -> RunWorkout {
        try validateLocalFile(url)
        let data = try readBoundedSourceData(at: url)
        return try importWorkout(from: data)
    }

    public func importWorkout(from data: Data) throws -> RunWorkout {
        try importWorkout(from: WorkoutImportInput(
            data: data,
            fileExtension: "json",
            suggestedName: platformLocalized("Imported Run")
        ))
    }

    public func importWorkout(from input: WorkoutImportInput) throws -> RunWorkout {
        try importWorkout(from: input, maxRoutePointCount: WorkoutImportResourceLimits.maxRoutePointCount)
    }

    func importWorkout(
        from input: WorkoutImportInput,
        maxRoutePointCount: Int
    ) throws -> RunWorkout {
        try WorkoutImportResourceLimits.validateSourceByteCount(input.data.count)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let raw: RawWorkout
        do {
            raw = try decoder.decode(RawWorkout.self, from: input.data)
        } catch let error as DecodingError {
            throw WorkoutImportError.parsingError(error.localizedDescription)
        }
        // JSONDecoder is not streaming, so the byte limit above is what bounds
        // decoding; this rejects the decoded route before it is converted.
        if raw.routePoints.count > maxRoutePointCount {
            throw WorkoutResourceLimitError.routePointLimitExceeded(
                count: raw.routePoints.count,
                limit: maxRoutePointCount
            )
        }
        var workout = try convertToWorkout(raw)
        if (workout.metadata.name == nil || workout.metadata.name?.isEmpty == true),
           !input.suggestedName.isEmpty {
            workout.metadata.name = (input.suggestedName as NSString).deletingPathExtension
        }
        return workout
    }

    // MARK: - Private

    private struct RawWorkout: Decodable {
        var metadata: WorkoutMetadata?
        var source: String?
        var routePoints: [RawRoutePoint]
        var recordedLaps: LossyRecordedLapCollection?
        var sourceStructureVersion: Int?
    }

    private struct RawRoutePoint: Codable {
        var timestamp: RawJSONTimestamp
        var latitude: Double
        var longitude: Double
        var altitudeMeters: Double?
        var distanceFromStartMeters: Double?
        var elapsedSeconds: Double?
        var speedMetersPerSecond: Double?
        var paceSecondsPerKilometer: Double?
        var heartRateBPM: Double?
        var cadence: Double?
        var powerWatts: Double?
        var groundContactTimeMilliseconds: Double?
        var verticalOscillationMillimeters: Double?
        var verticalRatioPercent: Double?
        var stanceTimeBalancePercent: Double?
        var stepLengthMeters: Double?
        var horizontalAccuracy: Double?
        var routeSegmentIndex: Int?
    }

    /// Decodes an ISO 8601 timestamp while retaining the literal UTC offset,
    /// mirroring `JSONDecoder`'s `.iso8601` strategy (no fractional seconds).
    private struct RawJSONTimestamp: Codable {
        let date: Date
        let utcOffsetSeconds: Int?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let parsed = JSONWorkoutImporter.parseISO8601(text) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO 8601 timestamp: \(text)"
                )
            }
            self.date = parsed
            self.utcOffsetSeconds = WorkoutTimestampOffsetScanner.utcOffsetSeconds(inISO8601Text: text)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(date)
        }
    }

    nonisolated(unsafe) private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let iso8601Lock = NSLock()

    private static func parseISO8601(_ string: String) -> Date? {
        iso8601Lock.lock()
        defer { iso8601Lock.unlock() }
        return iso8601Formatter.date(from: string)
    }

    private func convertToWorkout(_ raw: RawWorkout) throws -> RunWorkout {
        guard !raw.routePoints.isEmpty else {
            throw WorkoutImportError.missingData(platformLocalized("No route points found"))
        }

        var metadata = raw.metadata ?? WorkoutMetadata()
        if metadata.recordedUTCOffsetSeconds == nil {
            // Lazily: the answer is almost always the first point, and a route
            // may hold up to `maxRoutePointCount` of them.
            metadata.recordedUTCOffsetSeconds = raw.routePoints
                .lazy
                .compactMap(\.timestamp.utcOffsetSeconds)
                .first
        }
        let source = parseSource(raw.source)

        let validRawPoints = raw.routePoints.filter {
            GeoDistance.isValidCoordinate(lat: $0.latitude, lon: $0.longitude)
        }
        let invalidCoordinatePointCount = raw.routePoints.count - validRawPoints.count
        let hasCompleteSuppliedDistanceSeries = !validRawPoints.isEmpty
            && validRawPoints.allSatisfy { point in
                guard let distance = point.distanceFromStartMeters else { return false }
                return distance.isFinite && distance >= 0
            }

        var routePoints: [RoutePoint] = []
        let startDate = raw.routePoints.first?.timestamp.date ?? Date()

        for rawPoint in raw.routePoints {
            guard GeoDistance.isValidCoordinate(lat: rawPoint.latitude, lon: rawPoint.longitude) else {
                continue
            }

            let elapsed = rawPoint.elapsedSeconds ?? rawPoint.timestamp.date.timeIntervalSince(startDate)

            let point = RoutePoint(
                timestamp: rawPoint.timestamp.date,
                latitude: rawPoint.latitude,
                longitude: rawPoint.longitude,
                altitudeMeters: rawPoint.altitudeMeters,
                distanceFromStartMeters: rawPoint.distanceFromStartMeters ?? 0,
                elapsedSeconds: elapsed,
                speedMetersPerSecond: rawPoint.speedMetersPerSecond,
                paceSecondsPerKilometer: rawPoint.paceSecondsPerKilometer,
                heartRateBPM: rawPoint.heartRateBPM,
                cadence: rawPoint.cadence,
                powerWatts: Self.plausible(rawPoint.powerWatts, MetricValidation.isValidPower),
                groundContactTimeMilliseconds: Self.plausible(
                    rawPoint.groundContactTimeMilliseconds,
                    MetricValidation.isValidGroundContactTime),
                verticalOscillationMillimeters: Self.plausible(
                    rawPoint.verticalOscillationMillimeters,
                    MetricValidation.isValidVerticalOscillation),
                verticalRatioPercent: Self.plausible(
                    rawPoint.verticalRatioPercent,
                    MetricValidation.isValidVerticalRatio),
                stanceTimeBalancePercent: Self.plausible(
                    rawPoint.stanceTimeBalancePercent,
                    MetricValidation.isValidStanceTimeBalance),
                stepLengthMeters: Self.plausible(
                    rawPoint.stepLengthMeters,
                    MetricValidation.isValidStepLength),
                horizontalAccuracy: rawPoint.horizontalAccuracy,
                routeSegmentIndex: rawPoint.routeSegmentIndex ?? 0
            )
            routePoints.append(point)
        }

        guard !routePoints.isEmpty else {
            throw WorkoutImportError.missingData(platformLocalized("No valid route points found"))
        }

        // Optional recorded laps from native JSON. Structurally malformed
        // elements are counted and skipped; decoded values are sanitised by
        // RunWorkout before analysis. Calculated splits stay separate.
        let provisionalLaps = raw.recordedLaps?.values ?? []
        let structurallyMalformedLapCount = raw.recordedLaps?.malformedElementCount ?? 0

        // Build workout and analyze
        var workout = RunWorkout(
            metadata: metadata,
            source: source,
            routePoints: routePoints,
            recordedLaps: provisionalLaps
        )
        if let version = raw.sourceStructureVersion {
            workout.sourceStructureVersion = max(0, version)
        } else {
            // Without an explicit version: an explicit recordedLaps key means the
            // file is structure-aware (possibly empty). Omitting the key is the
            // pre-feature shape and decodes as legacy.
            workout.sourceStructureVersion = raw.recordedLaps != nil
                ? RunWorkout.currentSourceStructureVersion
                : RunWorkout.legacySourceStructureVersion
        }

        // Run analysis (rederives canonical lap metrics; does not invent laps)
        let analyzer = WorkoutAnalyzer()
        try analyzer.normalizeAndAnalyze(
            &workout,
            distancePolicy: hasCompleteSuppliedDistanceSeries
                ? .useSuppliedDistancesWhenValid
                : .computeFromCoordinates,
            sourceInvalidCoordinatePointCount: invalidCoordinatePointCount
        )
        if structurallyMalformedLapCount > 0 {
            workout.recordedLapDiagnostics = workout.recordedLapDiagnostics
                .includingStructurallyMalformedLaps(
                    structurallyMalformedLapCount,
                    validLapCount: workout.recordedLaps.count
                )
            if !workout.analysisWarnings.contains(.recordedLapsMalformedSkipped) {
                workout.analysisWarnings.append(.recordedLapsMalformedSkipped)
            }
        }

        return workout
    }

    /// Power and running dynamics are the fields a hand-written or
    /// third-party JSON file is most likely to carry in the wrong unit, so
    /// an out-of-range value is dropped at the boundary rather than
    /// persisted; every consumer applies the same `MetricValidation` check.
    private static func plausible(
        _ value: Double?,
        _ isValid: (Double) -> Bool
    ) -> Double? {
        guard let value, isValid(value) else { return nil }
        return value
    }

    private func parseSource(_ source: String?) -> WorkoutSource {
        guard let source = source else { return .json }
        return WorkoutSource(rawValue: source) ?? .json
    }
}
