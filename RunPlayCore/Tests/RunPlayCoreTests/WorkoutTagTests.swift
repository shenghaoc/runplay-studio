import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutTagTests {
    private let policy = WorkoutTagPolicy.default

    @Test func testNormalizeValidUnicodeName() throws {
        let name = try policy.normalizeName("  Race 🏃‍♂️  ")
        #expect(name.display == "Race 🏃‍♂️")
        #expect(!name.folded.isEmpty)
    }

    @Test(arguments: [
        ("   ", WorkoutTagPolicy.ValidationError.emptyName),
        ("Race\nDay", .containsLineBreak),
        ("Race\0Day", .containsNUL),
        (
            String(repeating: "a", count: WorkoutTagPolicy.default.maxNameScalars + 1),
            .nameTooLong(limit: WorkoutTagPolicy.default.maxNameScalars)
        ),
    ])
    func testInvalidNameRejected(name: String, expected: WorkoutTagPolicy.ValidationError) {
        #expect(throws: expected) {
            try policy.normalizeName(name)
        }
    }

    @Test func testTagLimit() {
        let error = #expect(throws: (any Error).self) {
            try policy.validateCanCreate(existingCount: policy.maxTags)
        }
        if let error {
            #expect(
                (error as? WorkoutTagPolicy.ValidationError) == .tagLimitReached(limit: policy.maxTags)
            )
        }
    }

    @Test func testTagsPerWorkoutLimit() {
        #expect(throws: (any Error).self) {
            try policy.validateAssignmentCount(policy.maxTagsPerWorkout + 1)
        }
    }

    @Test func testAssignmentNormalizesAndSortsTagIDs() {
        let a = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let assignment = WorkoutTagAssignment(workoutID: UUID(), tagIDs: [a, b, a])
        #expect(assignment.tagIDs == [b, a])
    }


    @Test func testSmartCollectionNamePolicy() throws {
        let policy = WorkoutSmartCollectionPolicy.default
        let name = try policy.normalizeName("  2026 Long Runs  ")
        #expect(name.display == "2026 Long Runs")
        #expect(throws: (any Error).self) {
            try policy.normalizeName("")
        }
        #expect(throws: (any Error).self) {
            try policy.normalizeName("a\nb")
        }
    }

    @Test func testSavedQueryHasNoClock() {
        let query = WorkoutLibrarySavedQuery(
            searchText: "race",
            filter: WorkoutLibraryFilter(tags: .untaggedOnly),
            sort: .distanceLongest
        )
        let runtime = query.makeRuntimeQuery(now: Date(timeIntervalSince1970: 1_700_000_000), calendar: .current)
        #expect(runtime.searchText == "race")
        #expect(runtime.sort == .distanceLongest)
        if case .untaggedOnly = runtime.filter.tags {
            // ok
        } else {
            Issue.record("Expected untaggedOnly")
        }
    }
}

@Suite struct WorkoutTagCaseTests {
    struct DuplicateRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let existing: String
        let color: WorkoutTagColor
        let candidate: String
        /// The expected error, or nil when any error passes.
        let expectedError: WorkoutTagPolicy.ValidationError?
    }

    @Test(arguments: [
        DuplicateRow(
            testDescription: "testCaseInsensitiveDuplicate",
            existing: "Race", color: .blue, candidate: "race",
            expectedError: .duplicateName("Race")
        ),
        DuplicateRow(
            testDescription: "testDiacriticInsensitiveDuplicate",
            existing: "café", color: .green, candidate: "CAFE", expectedError: nil
        ),
        // Fullwidth LATIN CAPITAL LETTER A vs ASCII A
        DuplicateRow(
            testDescription: "testWidthInsensitiveDuplicate",
            existing: "A", color: .gray, candidate: "\u{FF21}", expectedError: nil
        ),
    ])
    func foldedDuplicateNamesRejected(_ row: DuplicateRow) throws {
        let policy = WorkoutTagPolicy.default
        let existing = [WorkoutTag(name: row.existing, color: row.color)]
        let normalized = try policy.normalizeName(row.candidate)
        if let expectedError = row.expectedError {
            #expect(throws: expectedError) {
                try policy.validateUniqueName(normalized, existing: existing)
            }
        } else {
            #expect(throws: (any Error).self) {
                try policy.validateUniqueName(normalized, existing: existing)
            }
        }
    }
}
