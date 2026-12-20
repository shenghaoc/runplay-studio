import Foundation

/// The routes of one heatmap build, read one workout at a time.
///
/// Create it from the library's summaries. It applies the date filter and lists
/// in `workoutIDsToRead` the workouts whose routes the build needs. Append
/// each of those workouts in that order, then pass the routes to
/// `PersonalHeatmapBuilder.build(routes:configuration:isCancelled:)`. Only a
/// compact copy of each route's coordinates is kept, so the caller can release
/// a workout as soon as it is appended.
public struct PersonalHeatmapRoutes: Sendable {
    /// The workouts to append, in order.
    public let workoutIDsToRead: [UUID]
    /// The workouts the build was asked for.
    public let candidateCount: Int
    let excludedUndated: Int
    /// Workouts without a route, held out before the engine pass.
    let excludedNoRoute: Int
    /// Where each workout of `workoutIDsToRead` is in the workouts given to
    /// the initializer.
    let selectedIndices: [Int]
    /// The total distance of each appended workout.
    private(set) var distances: [Double] = []
    /// The coverage kernel's samples of every appended route, in order.
    private(set) var samples: [PersonalHeatmapRouteSample] = []
    /// The range of `samples` that holds each appended route.
    private(set) var workoutRanges: [Range<Int>] = []
    /// Points appended across all routes, for the cancellation check.
    private var pointCounter = 0

    /// - Parameters:
    ///   - workouts: The workouts the heatmap covers.
    ///   - dateFilter: The configuration's date filter.
    public init(workouts: [WorkoutSummary], dateFilter: PersonalHeatmapDateFilter) {
        self.init(
            candidates: workouts.map {
                Candidate(id: $0.id, date: $0.metadata.startDate ?? $0.firstPointTimestamp, pointCount: $0.pointCount)
            },
            dateFilter: dateFilter
        )
    }

    init(workouts: [RunWorkout], dateFilter: PersonalHeatmapDateFilter) {
        self.init(
            candidates: workouts.map {
                Candidate(id: $0.id, date: $0.metadata.startDate ?? $0.routePoints.first?.timestamp, pointCount: $0.pointCount)
            },
            dateFilter: dateFilter
        )
    }

    /// How many of `workoutIDsToRead` were appended.
    public var appendedCount: Int { distances.count }

    /// Appends the next workout of `workoutIDsToRead`.
    ///
    /// - Throws: `CancellationError` when cancelled; the workout is then not
    ///   appended. Cancellation is checked before the workout, whatever its
    ///   length, and every 2,048 points of the build.
    public mutating func append(_ workout: RunWorkout, isCancelled: @Sendable () -> Bool = { false }) throws {
        precondition(
            appendedCount < workoutIDsToRead.count && workoutIDsToRead[appendedCount] == workout.id,
            "append the workouts of workoutIDsToRead in order"
        )
        if isCancelled() { throw CancellationError() }
        let start = samples.count
        for point in workout.routePoints {
            pointCounter += 1
            if pointCounter.isMultiple(of: 2_048), isCancelled() {
                samples.removeSubrange(start...)
                throw CancellationError()
            }
            samples.append(PersonalHeatmapRouteSample(
                latitude: point.latitude, longitude: point.longitude,
                routeSegmentIndex: Int64(point.routeSegmentIndex)
            ))
        }
        workoutRanges.append(start..<samples.count)
        distances.append(workout.summary.totalDistanceMeters)
    }

    // MARK: - Date filter

    private struct Candidate {
        let id: UUID
        /// The start date, or the first point's time when the start is unknown.
        let date: Date?
        let pointCount: Int
    }

    private init(candidates: [Candidate], dateFilter: PersonalHeatmapDateFilter) {
        var eligible: [UUID] = []
        var indices: [Int] = []
        eligible.reserveCapacity(candidates.count)
        indices.reserveCapacity(candidates.count)
        var expectedPointCount = 0
        var excludedUndated = 0
        var excludedNoRoute = 0
        for (index, candidate) in candidates.enumerated() {
            // Date policy. Deliberately evaluated before route presence so a
            // workout that fails both is counted as it always was — undated —
            // and the two exclusion counters keep their existing meaning.
            if case .range(let start, let end) = dateFilter {
                guard let date = candidate.date else {
                    excludedUndated += 1
                    continue
                }
                if date < start || date > end {
                    continue
                }
            }
            // Route presence. A heatmap is coverage of ground actually run, so
            // a route-less workout — including an Apple Health export run with
            // summary and heart rate but no GPX — can never contribute a cell.
            // Holding it out here keeps empty routes out of the engine pass,
            // and its file is never read.
            guard candidate.pointCount > 0 else {
                excludedNoRoute += 1
                continue
            }
            eligible.append(candidate.id)
            indices.append(index)
            expectedPointCount += candidate.pointCount
        }
        workoutIDsToRead = eligible
        selectedIndices = indices
        candidateCount = candidates.count
        self.excludedUndated = excludedUndated
        self.excludedNoRoute = excludedNoRoute
        samples.reserveCapacity(expectedPointCount)
        workoutRanges.reserveCapacity(eligible.count)
    }
}
