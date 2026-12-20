import Foundation
import Testing
@testable import RunPlayCore

/// A build from routes read one workout at a time gives the snapshot that a
/// build from the workouts in memory gives.
@Suite struct PersonalHeatmapRoutesTests {
    private let start = Date(timeIntervalSince1970: 1_780_000_000)

    /// Out-and-back runs around a few start points, some with a pause, plus
    /// an undated run, a run without a route, and an undated run without one.
    private func makeLibrary() -> [RunWorkout] {
        var workouts: [RunWorkout] = []
        for index in 0..<24 {
            let day = start.addingTimeInterval(Double(index) * 86_400 * 5)
            let latitude = 47.37 + Double(index % 4) * 0.004
            let longitude = 8.54 + Double(index % 3) * 0.006
            let points = (0..<240).map { (step: Int) -> RoutePoint in
                let leg = step < 120 ? Double(step) : Double(240 - step)
                return RoutePoint(
                    timestamp: day.addingTimeInterval(Double(step) * 5),
                    latitude: latitude + leg * 0.00009,
                    longitude: longitude + leg * 0.00004 * Double(index % 5 + 1),
                    elapsedSeconds: Double(step) * 5,
                    routeSegmentIndex: index % 6 == 0 && step >= 160 ? 1 : 0
                )
            }
            workouts.append(RunWorkout(
                metadata: WorkoutMetadata(name: "Run \(index)", startDate: day),
                source: .gpx,
                routePoints: points,
                summary: RunSummary(totalDistanceMeters: 2_400 + Double(index), totalElapsedSeconds: 1_200)
            ))
        }
        workouts[5].metadata.startDate = nil
        workouts.append(RunWorkout(
            metadata: WorkoutMetadata(name: "Treadmill", startDate: start),
            source: .healthKit,
            routePoints: [],
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_500)
        ))
        workouts.append(RunWorkout(
            metadata: WorkoutMetadata(name: "Undated treadmill", startDate: nil),
            source: .healthKit,
            routePoints: [],
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_500)
        ))
        return workouts
    }

    private var configurations: [PersonalHeatmapConfiguration] {
        let range = PersonalHeatmapDateFilter.range(
            start: start.addingTimeInterval(86_400 * 20),
            end: start.addingTimeInterval(86_400 * 80)
        )
        return [
            PersonalHeatmapConfiguration(dateFilter: .allTime, cellSizeMeters: 25, minimumWorkoutCount: 1),
            PersonalHeatmapConfiguration(dateFilter: range, cellSizeMeters: 50, minimumWorkoutCount: 2),
            PersonalHeatmapConfiguration(dateFilter: .allTime, cellSizeMeters: 100, minimumWorkoutCount: 3),
            // A budget this small makes the builder coarsen the cells.
            PersonalHeatmapConfiguration(
                dateFilter: .allTime, cellSizeMeters: 25, minimumWorkoutCount: 1, maximumRenderedCellCount: 40
            )
        ]
    }

    private func streamed(
        _ workouts: [RunWorkout],
        configuration: PersonalHeatmapConfiguration
    ) throws -> PersonalHeatmapSnapshot {
        var routes = PersonalHeatmapRoutes(
            workouts: workouts.map(WorkoutSummary.init),
            dateFilter: configuration.dateFilter
        )
        let byID = Dictionary(uniqueKeysWithValues: workouts.map { ($0.id, $0) })
        for id in routes.workoutIDsToRead {
            try routes.append(#require(byID[id]))
        }
        return try PersonalHeatmapBuilder().build(routes: routes, configuration: configuration)
    }

    @Test func testStreamedBuildEqualsBuildFromWorkouts() throws {
        let workouts = makeLibrary()
        for configuration in configurations {
            let expected = try PersonalHeatmapBuilder().build(workouts: workouts, configuration: configuration)
            #expect(!expected.cells.isEmpty)
            #expect(try streamed(workouts, configuration: configuration) == expected)
        }
        let coarsened = try streamed(workouts, configuration: configurations[3])
        #expect(coarsened.statistics.resolutionWasAdjusted)
    }

    /// Runs outside the date range or without a route are never read.
    @Test func testOnlyRunsTheBuildNeedsAreRead() {
        let workouts = makeLibrary()
        let range = configurations[1].dateFilter
        let routes = PersonalHeatmapRoutes(workouts: workouts.map(WorkoutSummary.init), dateFilter: range)
        guard case .range(let from, let to) = range else { Issue.record("range expected"); return }
        let expected = workouts.filter { workout in
            guard let date = workout.metadata.startDate ?? workout.routePoints.first?.timestamp else { return false }
            return workout.hasRoute && date >= from && date <= to
        }
        #expect(routes.workoutIDsToRead == expected.map(\.id))
        #expect(routes.candidateCount == workouts.count)

        let all = PersonalHeatmapRoutes(workouts: workouts.map(WorkoutSummary.init), dateFilter: .allTime)
        #expect(all.workoutIDsToRead.count == workouts.count - 2)
    }

    @Test func testCancellationWhileAppendingThrows() {
        let workouts = makeLibrary()
        var routes = PersonalHeatmapRoutes(workouts: workouts.map(WorkoutSummary.init), dateFilter: .allTime)
        var long = workouts[0]
        long.routePoints = Array(repeating: long.routePoints[0], count: 4_096)
        let first = long
        let error = #expect(throws: (any Error).self) {
            try routes.append(first) { true }
        }
        if let error {
            #expect(error is CancellationError)
        }
    }

    /// Two workouts can carry one ID (an edited copy). Both are covered, each
    /// with its own route.
    @Test func testWorkoutsThatShareAnIDKeepTheirOwnRoutes() throws {
        let workouts = makeLibrary()
        var copy = workouts[1]
        copy.routePoints = workouts[2].routePoints
        let withCopy = [workouts[1], copy]
        var other = workouts[2]
        other.metadata.startDate = workouts[1].metadata.startDate
        let distinct = [workouts[1], other]

        let configuration = configurations[0]
        let fromCopy = try PersonalHeatmapBuilder().build(workouts: withCopy, configuration: configuration)
        let fromDistinct = try PersonalHeatmapBuilder().build(workouts: distinct, configuration: configuration)
        #expect(fromCopy.statistics.includedWorkoutCount == 2)
        #expect(fromCopy.cells == fromDistinct.cells)
    }

    /// A cancelled build appends nothing, whatever the route's length.
    @Test func testCancellationBeforeAppendingThrows() {
        let workouts = makeLibrary()
        var routes = PersonalHeatmapRoutes(workouts: workouts.map(WorkoutSummary.init), dateFilter: .allTime)
        let error = #expect(throws: (any Error).self) {
            try routes.append(workouts[0]) { true }
        }
        if let error {
            #expect(error is CancellationError)
        }
        #expect(routes.appendedCount == 0)
    }
}
