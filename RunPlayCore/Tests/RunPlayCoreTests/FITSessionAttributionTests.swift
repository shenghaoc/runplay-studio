import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

/// Boundary resolution, record/event/lap attribution, and cancellation.
@Suite struct FITSessionAttributionTests {

    // MARK: - Helpers

    private func session(
        start: UInt32?,
        end: UInt32?,
        elapsedSeconds: UInt32? = nil,
        sport: FITSport? = .running,
        firstLapIndex: UInt16? = nil,
        numberOfLaps: UInt16? = nil
    ) -> FITSessionMessage {
        var message = FITSessionMessage()
        message.startTime = start
        message.timestamp = end
        message.totalElapsedTime = elapsedSeconds.map { $0 * 1_000 }
        message.sport = sport?.rawValue
        message.firstLapIndex = firstLapIndex
        message.numberOfLaps = numberOfLaps
        return message
    }

    private func record(_ timestamp: UInt32?) -> FITRecordMessage {
        var message = FITRecordMessage()
        message.timestamp = timestamp
        return message
    }

    private func lap(
        messageIndex: UInt16?,
        start: UInt32?,
        end: UInt32?
    ) -> FITLapMessage {
        var message = FITLapMessage()
        message.messageIndex = messageIndex
        message.startTime = start
        message.timestamp = end
        return message
    }

    // MARK: - Boundary resolution

    @Test func testStartDerivedFromEndMinusElapsedWhenStartTimeInvalid() {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: nil, end: 500, elapsedSeconds: 120)
        ])
        #expect(prepared.range(at: 0)?.start == 380)
        #expect(prepared.range(at: 0)?.end == 500)
    }

    @Test func testMissingStartIsNotImportable() {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: nil, end: 500, elapsedSeconds: nil)
        ])
        #expect(prepared.range(at: 0) == nil)
        #expect(prepared.problem(at: 0) == .missingStart)
    }

    @Test func testMissingEndFallsBackToNextOrderedSessionStart() {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 100, end: nil),
            session(start: 400, end: 500)
        ])
        let first = prepared.range(at: 0)
        #expect(first?.end == 400)
        #expect(first?.upperExclusive == 400, "Derived end must be exclusive")
        #expect(first?.endWasDerived == true)
    }

    @Test func testMissingEndWithNoNextSessionIsNotImportable() {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 400, end: 500),
            session(start: 600, end: nil)
        ])
        #expect(prepared.range(at: 1) == nil)
        #expect(prepared.problem(at: 1) == .missingEnd)
    }

    @Test func testMissingEndWithUnorderedNextSessionIsNotImportable() {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 600, end: nil),
            session(start: 100, end: 200)
        ])
        #expect(prepared.range(at: 0) == nil)
        #expect(prepared.problem(at: 0) == .missingEnd)
    }

    @Test func testEndBeforeStartIsInvalidOrder() {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 900, end: 100)
        ])
        #expect(prepared.problem(at: 0) == .invalidOrder)
    }

    // MARK: - Shared boundary

    @Test func testSharedBoundaryRecordBelongsToLaterSession() throws {
        let sessions = [
            session(start: 100, end: 200),
            session(start: 200, end: 300)
        ]
        let prepared = FITSessionAttribution.prepare(sessions: sessions)
        #expect(prepared.ambiguousIndexes.isEmpty, "Touching ranges are not overlapping")

        let owners = try FITSessionAttribution.attributeOwners(
            timestamps: [150, 200, 250],
            orderedRanges: prepared.orderedRanges
        )
        #expect(owners == [0, 1, 1])
    }

    @Test func testZeroLengthSessionDoesNotDemoteItself() throws {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 100, end: 100)
        ])
        let owners = try FITSessionAttribution.attributeOwners(
            timestamps: [100],
            orderedRanges: prepared.orderedRanges
        )
        #expect(owners == [0])
    }

    // MARK: - Overlap

    @Test func testMaterialOverlapMarksBothSessionsAmbiguous() throws {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 100, end: 300),
            session(start: 200, end: 400)
        ])
        #expect(prepared.ambiguousIndexes == [0, 1])
        #expect(prepared.orderedRanges.isEmpty)

        let owners = try FITSessionAttribution.attributeOwners(
            timestamps: [250],
            orderedRanges: prepared.orderedRanges
        )
        #expect(
            owners == [FITSessionAttribution.unattributed],
            "Overlapping records must not be guessed into a session"
        )
    }

    @Test func testNonOverlappingThirdSessionStaysImportable() {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 100, end: 300),
            session(start: 200, end: 400),
            session(start: 500, end: 600)
        ])
        #expect(prepared.ambiguousIndexes == [0, 1])
        #expect(prepared.orderedRanges.map(\.sourceIndex) == [2])
    }

    // MARK: - Record attribution

    /// Timestamps 200 and 300 are the two range ends that no other session
    /// shares: an inclusive end keeps its boundary record.
    @Test func testRecordsSplitBetweenSequentialSessions() throws {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 100, end: 200),
            session(start: 300, end: 400)
        ])
        let records = [100, 150, 200, 250, 300, 400].map { record(UInt32($0)) }
        let owners = try FITSessionAttribution.attributeOwners(
            timestamps: records.map(\.timestamp),
            orderedRanges: prepared.orderedRanges
        )
        #expect(owners == [0, 0, 0, -1, 1, 1])

        let buckets = try FITSessionAttribution.buckets(owners: owners, sessionCount: 2)
        #expect(buckets[0] == [0, 1, 2])
        #expect(buckets[1] == [4, 5])
    }

    @Test func testUntimestampedRecordsAreExcluded() throws {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 100, end: 200),
            session(start: 300, end: 400)
        ])
        let records = [record(120), record(nil), record(320)]
        let owners = try FITSessionAttribution.attributeOwners(
            timestamps: records.map(\.timestamp),
            orderedRanges: prepared.orderedRanges
        )
        #expect(owners == [0, FITSessionAttribution.unattributed, 1])
    }

    @Test func testNonChronologicalSourceOrderStillAttributesCorrectlyAndPreservesOrder() throws {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 100, end: 200),
            session(start: 300, end: 400)
        ])
        // Deliberately out of order in the container.
        let timestamps: [UInt32?] = [350, 100, 400, 150, 300]
        let owners = try FITSessionAttribution.attributeOwners(
            timestamps: timestamps,
            orderedRanges: prepared.orderedRanges
        )
        #expect(owners == [1, 0, 1, 0, 1])

        let buckets = try FITSessionAttribution.buckets(owners: owners, sessionCount: 2)
        #expect(buckets[0] == [1, 3], "Buckets must stay in source order")
        #expect(buckets[1] == [0, 2, 4])
    }

    // MARK: - Event attribution

    @Test func testEventsScopedToOwningSession() throws {
        let prepared = FITSessionAttribution.prepare(sessions: [
            session(start: 100, end: 200),
            session(start: 300, end: 400)
        ])
        var pauseInFirst = FITEventMessage()
        pauseInFirst.timestamp = 150
        pauseInFirst.event = 0
        pauseInFirst.eventType = 1

        var untimestamped = FITEventMessage()
        untimestamped.event = 0
        untimestamped.eventType = 0

        var startInSecond = FITEventMessage()
        startInSecond.timestamp = 300
        startInSecond.event = 0
        startInSecond.eventType = 0

        let owners = try FITSessionAttribution.attributeOwners(
            timestamps: [pauseInFirst, untimestamped, startInSecond].map(\.timestamp),
            orderedRanges: prepared.orderedRanges
        )
        #expect(owners == [0, FITSessionAttribution.unattributed, 1])
    }

    // MARK: - Lap attribution

    @Test func testLapsAssociatedByFirstLapIndexAndCount() throws {
        let sessions = [
            session(start: 100, end: 200, firstLapIndex: 0, numberOfLaps: 2),
            session(start: 300, end: 400, firstLapIndex: 2, numberOfLaps: 1)
        ]
        let laps = [
            lap(messageIndex: 0, start: 100, end: 150),
            lap(messageIndex: 1, start: 150, end: 200),
            lap(messageIndex: 2, start: 300, end: 400)
        ]
        let prepared = FITSessionAttribution.prepare(sessions: sessions)
        let result = try FITSessionAttribution.attributeLaps(
            laps: laps,
            sessions: sessions,
            prepared: prepared
        )
        #expect(result[0] == [0, 1])
        #expect(result[1] == [2])
    }

    @Test func testLapMessageIndexUsesLowerTwelveBits() throws {
        // Bit 15 is the FIT `selected` flag; it must not shift the ordinal.
        let sessions = [session(start: 100, end: 200, firstLapIndex: 0, numberOfLaps: 1)]
        let laps = [lap(messageIndex: 0x8000, start: 100, end: 200)]
        let prepared = FITSessionAttribution.prepare(sessions: sessions)
        let result = try FITSessionAttribution.attributeLaps(
            laps: laps,
            sessions: sessions,
            prepared: prepared
        )
        #expect(result[0] == [0])
    }

    @Test func testLapTimestampFallbackWhenIndexMetadataAbsent() throws {
        let sessions = [
            session(start: 100, end: 200),
            session(start: 300, end: 400)
        ]
        let laps = [
            lap(messageIndex: nil, start: 120, end: 180),
            lap(messageIndex: nil, start: 320, end: 380)
        ]
        let prepared = FITSessionAttribution.prepare(sessions: sessions)
        let result = try FITSessionAttribution.attributeLaps(
            laps: laps,
            sessions: sessions,
            prepared: prepared
        )
        #expect(result[0] == [0])
        #expect(result[1] == [1])
    }

    @Test func testUnattributableLapIsExcluded() throws {
        let sessions = [
            session(start: 100, end: 200),
            session(start: 300, end: 400)
        ]
        let laps = [lap(messageIndex: nil, start: nil, end: nil)]
        let prepared = FITSessionAttribution.prepare(sessions: sessions)
        let result = try FITSessionAttribution.attributeLaps(
            laps: laps,
            sessions: sessions,
            prepared: prepared
        )
        #expect(result.allSatisfy { $0.isEmpty })
    }

    @Test func testConflictingIndexClaimsFallBackToTimestamps() throws {
        // Both sessions claim lap ordinal 0. Neither may own it by index.
        let sessions = [
            session(start: 100, end: 200, firstLapIndex: 0, numberOfLaps: 1),
            session(start: 300, end: 400, firstLapIndex: 0, numberOfLaps: 1)
        ]
        let laps = [lap(messageIndex: 0, start: 320, end: 380)]
        let prepared = FITSessionAttribution.prepare(sessions: sessions)
        let result = try FITSessionAttribution.attributeLaps(
            laps: laps,
            sessions: sessions,
            prepared: prepared
        )
        #expect(result[0].isEmpty)
        #expect(result[1] == [0], "Timestamp fallback resolves the conflicted lap")
    }

    @Test func testNoLapAppearsInTwoSessions() throws {
        let sessions = [
            session(start: 100, end: 200, firstLapIndex: 0, numberOfLaps: 1),
            session(start: 300, end: 400)
        ]
        // The indexed lap also falls inside session 1's timestamp range.
        let laps = [lap(messageIndex: 0, start: 350, end: 380)]
        let prepared = FITSessionAttribution.prepare(sessions: sessions)
        let result = try FITSessionAttribution.attributeLaps(
            laps: laps,
            sessions: sessions,
            prepared: prepared
        )
        let owners = result.enumerated().flatMap { index, laps in laps.map { _ in index } }
        #expect(owners.count == 1, "A lap may belong to at most one session")
        #expect(result[0] == [0], "Index metadata wins over timestamp range")
    }

    @Test func testSessionDeclaringZeroLapsAbsorbsNoStrayLaps() throws {
        let sessions = [
            session(start: 100, end: 200, firstLapIndex: 0, numberOfLaps: 0),
            session(start: 300, end: 400)
        ]
        let laps = [lap(messageIndex: nil, start: 120, end: 180)]
        let prepared = FITSessionAttribution.prepare(sessions: sessions)
        let result = try FITSessionAttribution.attributeLaps(
            laps: laps,
            sessions: sessions,
            prepared: prepared
        )
        #expect(result[0].isEmpty)
        #expect(result[1].isEmpty)
    }

    // MARK: - Cancellation

    @Test func testMessageIndexBuildChecksCancellationDuringAttribution() {
        let sessions = [
            session(start: 0, end: 5_000),
            session(start: 10_000, end: 15_000)
        ]
        let records = (0..<10_000).map { record(UInt32($0)) }
        let decodedFile = FITDecodedFile(sessions: sessions, records: records)
        // Entry and boundary preparation take two checks, the owner walk takes
        // one at its start, and the chronological-order pass takes ten at a
        // 1,000-record stride. Cancel on the next check to prove the
        // attribution walk itself remains interruptible.
        let probe = AttributionCancellationProbe(cancelOnCheck: 14)

        let error = #expect(throws: (any Error).self) {
            try FITSessionMessageIndex.build(
                decodedFile: decodedFile,
                cancellationCheckStride: 1_000,
                isCancelled: { probe.check() }
            )
        }
        if let error {
            #expect(error is CancellationError)
        }
        #expect(probe.checkCount >= 14)
    }
}

private final class AttributionCancellationProbe: Sendable {
    private let cancelOnCheck: Int
    private let checks = Mutex(0)

    init(cancelOnCheck: Int) {
        self.cancelOnCheck = cancelOnCheck
    }

    var checkCount: Int {
        checks.withLock { $0 }
    }

    func check() -> Bool {
        checks.withLock {
            $0 += 1
            return $0 >= cancelOnCheck
        }
    }
}
