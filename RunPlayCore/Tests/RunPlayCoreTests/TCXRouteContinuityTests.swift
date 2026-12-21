import Foundation
import Testing
@testable import RunPlayCore

@Suite struct TCXRouteContinuityTests {

    @Test func testFirstPointIsContinuous() {
        let next = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 1.3,
            longitude: 103.8,
            timestamp: Date()
        )
        #expect(
            TCXRouteContinuityResolver.decide(previous: nil, next: next) == .continuous
        )
    }

    @Test func testSparseSmallStepBoundaryRemainsContinuous() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let previous = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 1.3000,
            longitude: 103.8000,
            timestamp: t0
        )
        let next = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 1.3001,
            longitude: 103.8001,
            timestamp: t0.addingTimeInterval(20)
        )
        #expect(
            TCXRouteContinuityResolver.decide(previous: previous, next: next) == .continuous
        )
    }

    @Test func testFastMiddleDistanceBoundaryRemainsContinuous() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let previous = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 1.3000,
            longitude: 103.8000,
            timestamp: t0
        )
        let next = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 1.3008,
            longitude: 103.8000,
            timestamp: t0.addingTimeInterval(5)
        )
        #expect(
            TCXRouteContinuityResolver.decide(previous: previous, next: next) == .continuous
        )
    }

    @Test func testSlowMiddleDistanceBoundaryIsDiscontinuous() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let previous = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 1.3000,
            longitude: 103.8000,
            timestamp: t0
        )
        let next = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 1.3008,
            longitude: 103.8000,
            timestamp: t0.addingTimeInterval(20)
        )
        #expect(
            TCXRouteContinuityResolver.decide(previous: previous, next: next) == .discontinuous
        )
    }

    @Test func testForcedTimeGapIsDiscontinuous() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let previous = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 1.3000,
            longitude: 103.8000,
            timestamp: t0
        )
        let next = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 1.3001,
            longitude: 103.8001,
            timestamp: t0.addingTimeInterval(120)
        )
        #expect(
            TCXRouteContinuityResolver.decide(previous: previous, next: next) == .discontinuous
        )
    }

    @Test func testForcedRelocationIsDiscontinuous() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let previous = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 1.3000,
            longitude: 103.8000,
            timestamp: t0
        )
        let next = TCXRouteContinuityResolver.ContinuityPoint(
            latitude: 2.0000,
            longitude: 104.0000,
            timestamp: t0.addingTimeInterval(5)
        )
        #expect(
            TCXRouteContinuityResolver.decide(previous: previous, next: next) == .discontinuous
        )
    }
}
