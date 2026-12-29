import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

/// Pass-orchestration tests: incremental assignment and representative
/// derivation.
@Suite struct RouteGroupingServiceTests {    private let service = RouteGroupingService()

    private func inMemoryLoader(_ workouts: [RunWorkout]) -> @Sendable (UUID) async throws -> RunWorkout? {
        let byID = Dictionary(uniqueKeysWithValues: workouts.map { ($0.id, $0) })
        return { id in byID[id] }
    }

    /// Signature helper: group membership map (workout id → group id).
    private func membership(
        _ assignments: [WorkoutRouteGroupAssignment]
    ) -> [UUID: UUID?] {
        var map: [UUID: UUID?] = [:]
        for assignment in assignments {
            map[assignment.workoutID] = assignment.groupID
        }
        return map
    }

    // MARK: - Incremental assignment

    @Test func testIncrementalAssignGroupsRepeatsOfOneLoop() async throws {
        let runs = (0..<4).map {
            RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: $0)
        }
        var groups: [WorkoutRouteGroup] = []
        var records: [WorkoutRouteGroupAssignment] = []

        for run in runs {
            let result = try await service.assign(
                newWorkouts: [run],
                existingGroups: groups,
                policy: .default,
                representativeLoader: inMemoryLoader(runs)
            )
            groups = result.groups
            records.append(contentsOf: result.assignments)
        }

        #expect(groups.count == 1, "four repeats of one loop must form one group")
        let assigned = membership(records).values.compactMap { $0 }
        #expect(assigned.count == 4)
        #expect(Set(assigned).count == 1)
    }

    /// Ten equal groups, more than run at the same time. The first group is
    /// matched last, and still wins the tie and names the error.
    @Test func testTheFirstGroupWinsATieWhateverFinishesFirst() async throws {
        struct Unreadable: Error, Equatable { let id: UUID }
        let run = RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: 0)
        let facts = RouteGroupingRouteFacts(workout: run)
        let groups = (0..<10).map { _ in
            WorkoutRouteGroup(representativeSummary: WorkoutRouteGroupSummary(workoutID: UUID(), startDate: nil, facts: facts))
        }
        let first = try #require(groups[0].representativeSummary?.workoutID)
        for fails in [false, true] {
            let assign = {
                try await self.service.assign(
                    newWorkouts: [run], existingGroups: groups, policy: .default,
                    representativeLoader: { id in
                        if id == first { try await Task.sleep(for: .milliseconds(50)) }
                        if fails { throw Unreadable(id: id) }
                        return run
                    }
                )
            }
            if fails {
                await #expect(throws: Unreadable(id: first)) { try await assign() }
            } else {
                #expect(try await assign().assignments.map(\.groupID) == [groups[0].id])
            }
        }
    }

    @Test func testIncrementalAssignmentCreatesSingletonForUniqueRoute() async throws {
        let loop = RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: 0)
        let otherLoop = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.rectangleLoop(
                widthMeters: 1_000,
                heightMeters: 400,
                date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
            ),
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
        )

        let first = try await service.assign(
            newWorkouts: [loop],
            existingGroups: [],
            policy: .default,
            representativeLoader: inMemoryLoader([loop])
        )
        #expect(first.createdCount == 1)

        let second = try await service.assign(
            newWorkouts: [otherLoop],
            existingGroups: first.groups,
            policy: .default,
            representativeLoader: inMemoryLoader([loop, otherLoop])
        )
        #expect(second.joinedCount == 0)
        #expect(second.createdCount == 1)
        #expect(second.groups.count == 2)
    }

    @Test func testNonParticipatingWorkoutReceivesNilAssignment() async throws {
        let date = RouteGroupingFixtures.epoch
        let tiny = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.squareLoop(sideMeters: 80),
            date: date
        )

        let result = try await service.assign(
            newWorkouts: [tiny],
            existingGroups: [],
            policy: .default,
            representativeLoader: inMemoryLoader([tiny])
        )

        #expect(result.assignments.count == 1)
        #expect(result.assignments[0].groupID == nil)
        #expect(result.groups.isEmpty)
    }

    // MARK: - Representative derivation

    @Test func testRepresentativePrefersCleanestGPSThenDensestThenEarliest() async throws {
        // Same loop through the service: the earlier run is clean and a
        // later run carries a discarded-point count.
        let clean = RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: 0, noiseMeters: 0)
        let noisyDate = RouteGroupingFixtures.epoch.addingTimeInterval(2 * 86_400)
        let noisy = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.seededNoise(
                on: RouteGroupingFixtures.squareLoop(sideMeters: 1_250, date: noisyDate),
                noiseMeters: 8,
                seed: 99
            ),
            date: noisyDate
        )
        // Simulate a route-quality penalty via the diagnostics field.
        let withDiscards = workoutWithDiscardedCoordinatePoints(noisy, discarded: 5)

        let result = try await service.assign(
            newWorkouts: [clean, withDiscards],
            existingGroups: [],
            policy: .default,
            representativeLoader: inMemoryLoader([clean, withDiscards])
        )

        #expect(result.groups.count == 1)
        #expect(result.groups[0].representativeSummary?.workoutID == clean.id)

        // The ranking rule itself, one row for each rule. In each row the
        // winner loses on every later rule, so only the named rule decides.
        let early = RouteGroupingFixtures.epoch
        let late = early.addingTimeInterval(86_400)
        #expect(
            rankingFacts(points: 100, discarded: 0)
                .ranksAbove(rankingFacts(points: 200, discarded: 1), earlierDate: late, otherEarlierDate: early),
            "cleanest GPS: fewer discarded points win over density and date"
        )
        #expect(
            rankingFacts(points: 200, discarded: 1)
                .ranksAbove(rankingFacts(points: 100, discarded: 1), earlierDate: late, otherEarlierDate: early),
            "densest: with equal discards, more route points win over date"
        )
        #expect(
            rankingFacts(points: 100, discarded: 1)
                .ranksAbove(rankingFacts(points: 100, discarded: 1), earlierDate: early, otherEarlierDate: late),
            "earliest: with equal discards and density, the earlier start wins"
        )
        #expect(
            !(rankingFacts(points: 100, discarded: 1)
                .ranksAbove(rankingFacts(points: 100, discarded: 1), earlierDate: late, otherEarlierDate: early)),
            "earliest: the later start does not win"
        )
        #expect(
            !(rankingFacts(points: 100, discarded: 1)
                .ranksAbove(rankingFacts(points: 100, discarded: 1), earlierDate: early, otherEarlierDate: early)),
            "boundary: a full tie ranks neither above the other"
        )
    }

    private func rankingFacts(points: Int, discarded: Int) -> RouteGroupingRouteFacts {
        RouteGroupingRouteFacts(
            minLatitude: 0, maxLatitude: 0,
            minLongitude: 0, maxLongitude: 0,
            startLatitude: 0, startLongitude: 0,
            finishLatitude: 0, finishLongitude: 0,
            totalDistanceMeters: 5_000,
            routePointCount: points,
            discardedCoordinatePointCount: discarded
        )
    }

    private func workoutWithDiscardedCoordinatePoints(
        _ workout: RunWorkout,
        discarded: Int
    ) -> RunWorkout {
        var copy = workout
        copy.qualityDiagnostics = RouteQualityDiagnostics(
            discardedCoordinatePointCount: discarded
        )
        return copy
    }

    // MARK: - Cancellation

    @Test func testAssignmentCancellationLeavesNoPartialOutput() async throws {
        let runs = (0..<20).map { RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: $0) }

        // The pass starts, then cancels at its second check.
        let token = CancelAfterFirstCallCheckToken()
        await #expect(throws: CancellationError.self) {
            _ = try await service.assign(
                newWorkouts: runs,
                existingGroups: [],
                policy: .default,
                isCancelled: { token.isCancelled },
                representativeLoader: inMemoryLoader(runs)
            )
        }
    }
}

/// Thread-safe token that reports cancellation from the second call on.
private final class CancelAfterFirstCallCheckToken: Sendable {
    private let calls = Mutex(0)

    var isCancelled: Bool {
        calls.withLock {
            $0 += 1
            return $0 > 1
        }
    }
}
