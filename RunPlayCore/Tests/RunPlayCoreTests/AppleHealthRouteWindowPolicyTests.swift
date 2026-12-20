import Foundation
import Testing
@testable import RunPlayCore

@Suite struct AppleHealthRouteWindowPolicyTests {
    private let window = AppleHealthWorkoutWindow(startSeconds: 1_000, endSeconds: 1_600,
        activityType: "HKWorkoutActivityTypeRunning", utcOffsetSeconds: 0)

    private func points(_ offsets: [Double]) -> [RoutePoint] {
        offsets.map { RoutePoint(timestamp: Date(timeIntervalSince1970: 1_000 + $0), latitude: 0, longitude: 0) }
    }

    @Test func testBothToleranceBoundariesAreInclusiveAndOneSecondOutsideIsTrimmed() {
        #expect(AppleHealthRouteWindowPolicy.decision(for: points([-60, 0, 600, 660]), window: window) == .keep)
        #expect(AppleHealthRouteWindowPolicy.decision(for: points([-61, -60, 0, 600, 660, 661]), window: window) == .trim(1..<5))
    }

    @Test(arguments: [299.0, 300.0])
    func testFiveMinuteLimitIsInclusiveAtEitherEnd(excess: Double) {
        #expect(AppleHealthRouteWindowPolicy.decision(for: points([-excess, -60, 0, 600, 660, 600 + excess]), window: window) == .trim(1..<5))
    }

    @Test func testBeyondFiveMinuteLimitIsMismatch() {
        #expect(AppleHealthRouteWindowPolicy.decision(for: points([-301, 0, 600]), window: window) == .mismatch)
        #expect(AppleHealthRouteWindowPolicy.decision(for: points([0, 600, 901]), window: window) == .mismatch)
    }

    @Test func testNoOverlapIsMismatchEvenInsideTheTolerance() {
        #expect(AppleHealthRouteWindowPolicy.decision(for: points([-50, -10]), window: window) == .mismatch)
        #expect(AppleHealthRouteWindowPolicy.decision(for: points([610, 650]), window: window) == .mismatch)
    }

    @Test func testContainedShorterRouteIsKeptAndSharedReferenceHasNoAuthority() {
        let route = points([100, 500])
        #expect(AppleHealthRouteWindowPolicy.decision(for: route, window: window) == .keep)
        let other = AppleHealthWorkoutWindow(startSeconds: 2_000, endSeconds: 2_600,
            activityType: "HKWorkoutActivityTypeRunning", utcOffsetSeconds: 0)
        #expect(AppleHealthRouteWindowPolicy.decision(for: route, window: other) == .mismatch)
    }

    @Test func testTrimNeedsTwoRetainedPointsAndKeepsRepeatedBoundaryTimes() {
        #expect(AppleHealthRouteWindowPolicy.decision(for: points([-299, 899]), window: window) == .mismatch)
        #expect(AppleHealthRouteWindowPolicy.decision(for: points([-61, -60, -60, 660, 660, 661]), window: window) == .trim(1..<5))
    }

    /// Each track segment is sorted on its own, so a middle segment can run two
    /// hours past the workout while the route's first and last points sit inside
    /// it. A route out of time order as a whole is not kept.
    @Test func testRouteWhoseSegmentsAreOutOfTimeOrderIsAMismatch() {
        var route = points([0, 300, 7_200, 7_300, 400, 500])
        for index in route.indices {
            route[index].routeSegmentIndex = index / 2
        }
        #expect(AppleHealthRouteWindowPolicy.decision(for: route, window: window) == .mismatch)
    }

    private static let emptyRouteCases: [(offsets: [Double], label: String)] = [
        ([], "empty"),
        ([0.0], "single point"),
    ]

    @Test(arguments: AppleHealthRouteWindowPolicyTests.emptyRouteCases)
    func testEmptyAndSinglePointRoutesAreMismatches(offsets: [Double], label: String) {
        #expect(
            AppleHealthRouteWindowPolicy.decision(for: points(offsets), window: window) == .mismatch,
            Comment(rawValue: label)
        )
    }
}
