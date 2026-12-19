import Testing
import XCTest
@testable import RunPlayCore

final class WorkoutTagTests: XCTestCase {
    private let policy = WorkoutTagPolicy.default

    func testNormalizeValidUnicodeName() throws {
        let name = try policy.normalizeName("  Race 🏃‍♂️  ")
        XCTAssertEqual(name.display, "Race 🏃‍♂️")
        XCTAssertFalse(name.folded.isEmpty)
    }

    func testEmptyNameRejected() {
        XCTAssertThrowsError(try policy.normalizeName("   ")) { error in
            XCTAssertEqual(error as? WorkoutTagPolicy.ValidationError, .emptyName)
        }
    }

    func testLineBreakRejected() {
        XCTAssertThrowsError(try policy.normalizeName("Race\nDay")) { error in
            XCTAssertEqual(error as? WorkoutTagPolicy.ValidationError, .containsLineBreak)
        }
    }

    func testNULRejected() {
        XCTAssertThrowsError(try policy.normalizeName("Race\0Day")) { error in
            XCTAssertEqual(error as? WorkoutTagPolicy.ValidationError, .containsNUL)
        }
    }

    func testNameTooLongRejected() {
        let long = String(repeating: "a", count: policy.maxNameScalars + 1)
        XCTAssertThrowsError(try policy.normalizeName(long)) { error in
            XCTAssertEqual(
                error as? WorkoutTagPolicy.ValidationError,
                .nameTooLong(limit: policy.maxNameScalars)
            )
        }
    }

    func testTagLimit() {
        XCTAssertThrowsError(try policy.validateCanCreate(existingCount: policy.maxTags)) { error in
            XCTAssertEqual(
                error as? WorkoutTagPolicy.ValidationError,
                .tagLimitReached(limit: policy.maxTags)
            )
        }
    }

    func testTagsPerWorkoutLimit() {
        XCTAssertThrowsError(try policy.validateAssignmentCount(policy.maxTagsPerWorkout + 1))
    }

    func testAssignmentNormalizesAndSortsTagIDs() {
        let a = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let assignment = WorkoutTagAssignment(workoutID: UUID(), tagIDs: [a, b, a])
        XCTAssertEqual(assignment.tagIDs, [b, a])
    }

    func testColorUnknownTokenFallsBackToGray() throws {
        let json = Data(#""not-a-real-color""#.utf8)
        let color = try JSONDecoder().decode(WorkoutTagColor.self, from: json)
        XCTAssertEqual(color, .gray)
    }

    func testSmartCollectionNamePolicy() throws {
        let policy = WorkoutSmartCollectionPolicy.default
        let name = try policy.normalizeName("  2026 Long Runs  ")
        XCTAssertEqual(name.display, "2026 Long Runs")
        XCTAssertThrowsError(try policy.normalizeName(""))
        XCTAssertThrowsError(try policy.normalizeName("a\nb"))
    }

    func testSavedQueryHasNoClock() {
        let query = WorkoutLibrarySavedQuery(
            searchText: "race",
            filter: WorkoutLibraryFilter(tags: .untaggedOnly),
            sort: .distanceLongest
        )
        let runtime = query.makeRuntimeQuery(now: Date(timeIntervalSince1970: 1_700_000_000), calendar: .current)
        XCTAssertEqual(runtime.searchText, "race")
        XCTAssertEqual(runtime.sort, .distanceLongest)
        if case .untaggedOnly = runtime.filter.tags {
            // ok
        } else {
            XCTFail("Expected untaggedOnly")
        }
    }
}

@Suite struct WorkoutTagCaseTests {
    struct DuplicateRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let existing: String
        let color: WorkoutTagColor
        let candidate: String
        /// The error the former test checked, or nil when it checked only that one was thrown.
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
