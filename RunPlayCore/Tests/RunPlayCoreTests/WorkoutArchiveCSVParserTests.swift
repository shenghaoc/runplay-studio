import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutArchiveCSVParserTests {

    private let parser = WorkoutArchiveCSVParser()

    @Test func testUTF8BOMAndCRLF() throws {
        // Explicit CRLF + UTF-8 BOM (avoid multiline-string whitespace rules).
        let body = "Activity ID,Activity Name,Activity Type,Activity Date,Filename\r\n"
            + "1,Morning Run,Run,2024-01-01T08:00:00Z,activities/1.gpx\r\n"
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(contentsOf: body.utf8)

        let table = try parser.parseStravaActivitiesCSV(from: data)
        #expect(table.rows.count == 1)
        #expect(table.rows[0].activityID == "1")
        #expect(table.rows[0].activityName == "Morning Run")
        #expect(table.rows[0].activityType == "Run")
        #expect(table.rows[0].filename == "activities/1.gpx")
        #expect(table.rows[0].activityDate != nil)
        #expect(table.hasFilenameColumn)
    }

    @Test func testQuotedCommasAndEscapedQuotes() throws {
        let csv = """
        Activity ID,Activity Name,Activity Type,Filename
        2,"Run, ""fast"" loop",Run,activities/2.fit
        """
        let table = try parser.parseStravaActivitiesCSV(from: Data(csv.utf8))
        #expect(table.rows[0].activityName == "Run, \"fast\" loop")
    }

    @Test func testEmbeddedNewlineInQuotes() throws {
        let csv = "Activity ID,Activity Name,Filename\n3,\"Line1\nLine2\",activities/3.gpx\n"
        let table = try parser.parseStravaActivitiesCSV(from: Data(csv.utf8))
        #expect(table.rows.count == 1)
        #expect(table.rows[0].activityName == "Line1\nLine2")
    }

    @Test func testReorderedAndUnknownColumns() throws {
        let csv = """
        Filename,Extra,Activity Type,Activity ID,Activity Name
        activities/9.tcx,ignore-me,Trail Run,9,Hill
        """
        let table = try parser.parseStravaActivitiesCSV(from: Data(csv.utf8))
        #expect(table.rows[0].activityID == "9")
        #expect(table.rows[0].activityType == "Trail Run")
        #expect(table.unknownHeaders.contains("Extra"))
    }

    @Test func testMissingFilenameColumn() throws {
        let csv = """
        Activity ID,Activity Name,Activity Type
        5,No File,Run
        """
        let table = try parser.parseStravaActivitiesCSV(from: Data(csv.utf8))
        #expect(!table.hasFilenameColumn)
        #expect(table.rows[0].filename == nil)
    }

    @Test func testEmptyFields() throws {
        let csv = "Activity ID,Activity Name,Activity Type,Filename\n6,,Run,\n"
        let table = try parser.parseStravaActivitiesCSV(from: Data(csv.utf8))
        #expect(table.rows[0].activityID == "6")
        #expect(table.rows[0].activityName == nil)
        #expect(table.rows[0].filename == nil)
    }

    @Test func testOversizedField() {
        let policy = WorkoutArchiveSecurityPolicy(maxCSVFieldBytes: 8)
        let p = WorkoutArchiveCSVParser(policy: policy)
        let csv = "Activity ID,Activity Name\n1,toolongname\n"
        let error = #expect(throws: (any Error).self) {
            try p.parseStravaActivitiesCSV(from: Data(csv.utf8))
        }
        if let error {
            #expect((error as? WorkoutArchiveCSVError) == .oversizedField)
        }
    }

    @Test func testOversizedHeaderField() {
        let p = WorkoutArchiveCSVParser(policy: WorkoutArchiveSecurityPolicy(maxCSVFieldBytes: 8))
        let csv = "Activity ID,Activity Name\n1,A\n"
        #expect(throws: WorkoutArchiveCSVError.oversizedField) {
            try p.parseStravaActivitiesCSV(from: Data(csv.utf8))
        }
    }

    @Test func testOversizedHeaderRow() {
        let p = WorkoutArchiveCSVParser(policy: WorkoutArchiveSecurityPolicy(maxCSVRowBytes: 16))
        let csv = "Activity ID,Activity Name\n1,A\n"
        #expect(throws: WorkoutArchiveCSVError.oversizedRow) {
            try p.parseStravaActivitiesCSV(from: Data(csv.utf8))
        }
    }

    @Test func testRealStravaHeaderWithRepeatedColumns() throws {
        // Strava's export repeats some headers (Elapsed Time, Distance) and
        // writes dates as "MMM d, yyyy, h:mm:ss a" in a quoted field.
        let csv = "Activity ID,Activity Date,Activity Name,Activity Type,Elapsed Time,Distance,"
            + "Commute,Filename,Elapsed Time,Moving Time,Distance\n"
            + "0123,\"Jan 1, 2024, 8:00:00 AM\",Morning Run,Run,1800,5.01,false,"
            + "activities/123.fit.gz,1801,1750,\"5,012.3\"\n"
        let table = try parser.parseStravaActivitiesCSV(from: Data(csv.utf8))
        #expect(table.rows.count == 1)
        let row = table.rows[0]
        #expect(row.activityID == "0123", "IDs stay text; no number inference")
        #expect(row.activityDate == Date(timeIntervalSince1970: 1_704_096_000))
        #expect(row.filename == "activities/123.fit.gz")
        #expect(row.elapsedTimeSeconds == 1800, "the first repeated column wins")
        #expect(row.distanceMeters == 5.01)
        #expect(row.movingTimeSeconds == 1750)
    }

    @Test func testTooManyRows() {
        let policy = WorkoutArchiveSecurityPolicy(maxCSVRows: 2)
        let p = WorkoutArchiveCSVParser(policy: policy)
        let csv = "Activity ID,Activity Name\n1,A\n2,B\n"
        let error = #expect(throws: (any Error).self) {
            try p.parseStravaActivitiesCSV(from: Data(csv.utf8))
        }
        if let error {
            #expect((error as? WorkoutArchiveCSVError) == .tooManyRows)
        }
    }

    @Test func testMalformedQuotation() {
        let csv = "Activity ID,Activity Name\n1,\"unterminated\n"
        let error = #expect(throws: (any Error).self) {
            try parser.parseStravaActivitiesCSV(from: Data(csv.utf8))
        }
        if let error {
            #expect((error as? WorkoutArchiveCSVError) == .malformed)
        }
    }

    @Test func testCancellation() {
        let csv = "Activity ID,Activity Name\n1,A\n2,B\n3,C\n"
        let policy = WorkoutArchiveSecurityPolicy(cancellationCheckStride: 1)
        let p = WorkoutArchiveCSVParser(policy: policy)
        var count = 0
        let error = #expect(throws: (any Error).self) {
            try p.parseStravaActivitiesCSV(from: Data(csv.utf8), isCancelled: {
                count += 1
                return count > 3
            })
        }
        if let error {
            #expect((error as? WorkoutArchiveCSVError) == .cancelled)
        }
    }

    @Test func testPathMatchExactAndCaseInsensitiveAndAmbiguous() {
        let entries = ["export/activities/1.gpx", "export/activities/2.FIT"]
        if case .exact(let p) = WorkoutArchivePathValidator.matchPath("export/activities/1.gpx", in: entries) {
            #expect(p == "export/activities/1.gpx")
        } else {
            Issue.record("expected exact")
        }
        if case .caseInsensitive(let p) = WorkoutArchivePathValidator.matchPath("export/activities/2.fit", in: entries) {
            #expect(p == "export/activities/2.FIT")
        } else {
            Issue.record("expected case insensitive")
        }
        let amb = ["dirA/same.gpx", "dirB/same.gpx"]
        switch WorkoutArchivePathValidator.matchPath("same.gpx", in: amb) {
        case .ambiguous:
            break
        default:
            Issue.record("expected ambiguous for duplicate basenames")
        }
    }

    @Test func testPathMatchRejectsDuplicateExactEntries() {
        switch WorkoutArchivePathValidator.matchPath(
            "activities/1.gpx",
            in: ["activities/1.gpx", "activities/1.gpx"]
        ) {
        case .ambiguous:
            break
        default:
            Issue.record("duplicate exact paths must not select an arbitrary archive entry")
        }
    }

    @Test func testCandidateIDsRemainDistinctForDuplicateProviderIDs() {
        let rows = [
            StravaActivityMetadataRow(
                activityID: "42",
                activityName: "First",
                activityType: "Run",
                filename: "activities/first.gpx",
                rowIndex: 0
            ),
            StravaActivityMetadataRow(
                activityID: "42",
                activityName: "Second",
                activityType: "Run",
                filename: "activities/second.gpx",
                rowIndex: 1
            )
        ]
        let candidates = WorkoutArchiveCandidateBuilder.buildCandidates(
            metadataRows: rows,
            pathIndex: WorkoutArchivePathValidator.PathIndex(entries: [
                (path: "activities/first.gpx", value: ()), (path: "activities/second.gpx", value: ())
            ]),
            sizes: { (compressed: 0, uncompressed: 0) },
            existingWorkouts: []
        )

        #expect(Set(candidates.map(\.id)).count == 2)
        #expect(candidates[1].status == .duplicate)
    }

    @Test func testPathTraversalRejected() {
        if case .rejected = WorkoutArchivePathValidator.validate("../etc/passwd") {
            // ok
        } else {
            Issue.record("expected rejection")
        }
        if case .rejected = WorkoutArchivePathValidator.validate("/abs/path") {
            // ok
        } else {
            Issue.record("expected absolute rejection")
        }
        if case .rejected = WorkoutArchivePathValidator.validate("C:\\Windows\\x") {
            // ok
        } else {
            Issue.record("expected drive rejection")
        }
    }
}
