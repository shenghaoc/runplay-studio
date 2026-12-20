import Foundation
import Testing
@testable import RunPlayCore

@Suite struct FITSessionCandidateClassifierTests {

    @Test func testUnsupportedSportWinsOverOtherProblems() {
        let result = FITSessionCandidateClassifier.classify(
            sport: .unsupported,
            sportDisplayName: "Cycling",
            isUniqueWithinFile: false,
            isExistingInLibrary: true,
            boundaryProblem: .missingStart,
            isAmbiguous: true,
            overLimit: true,
            gpsRecordCount: 0
        )
        #expect(result.status == .unsupportedSport)
        #expect(result.detail?.contains("Cycling") == true)
    }

    @Test func testWithinFileDuplicateBeforeLibraryDuplicate() {
        let result = FITSessionCandidateClassifier.classify(
            sport: .running,
            sportDisplayName: "Running",
            isUniqueWithinFile: false,
            isExistingInLibrary: true,
            boundaryProblem: nil,
            isAmbiguous: false,
            overLimit: false,
            gpsRecordCount: 10
        )
        #expect(result.status == .duplicate)
        #expect(result.detail?.contains("this file") == true)
    }

    @Test func testLibraryDuplicate() {
        let result = FITSessionCandidateClassifier.classify(
            sport: .running,
            sportDisplayName: "Running",
            isUniqueWithinFile: true,
            isExistingInLibrary: true,
            boundaryProblem: nil,
            isAmbiguous: false,
            overLimit: false,
            gpsRecordCount: 10
        )
        #expect(result.status == .duplicate)
        #expect(result.detail?.contains("library") == true)
    }

    @Test func testBoundaryProblemBeforeAmbiguous() {
        let result = FITSessionCandidateClassifier.classify(
            sport: .running,
            sportDisplayName: "Running",
            isUniqueWithinFile: true,
            isExistingInLibrary: false,
            boundaryProblem: .missingEnd,
            isAmbiguous: true,
            overLimit: false,
            gpsRecordCount: 10
        )
        #expect(result.status == .invalidBoundaries)
    }

    @Test func testAmbiguousBeforeResourceLimit() {
        let result = FITSessionCandidateClassifier.classify(
            sport: .running,
            sportDisplayName: "Running",
            isUniqueWithinFile: true,
            isExistingInLibrary: false,
            boundaryProblem: nil,
            isAmbiguous: true,
            overLimit: true,
            gpsRecordCount: 0
        )
        #expect(result.status == .ambiguousAttribution)
    }

    @Test func testResourceLimitBeforeNoGPS() {
        let result = FITSessionCandidateClassifier.classify(
            sport: .running,
            sportDisplayName: "Running",
            isUniqueWithinFile: true,
            isExistingInLibrary: false,
            boundaryProblem: nil,
            isAmbiguous: false,
            overLimit: true,
            gpsRecordCount: 0
        )
        #expect(result.status == .exceedsResourceLimit)
    }

    @Test func testNoGPSWhenOtherwiseReady() {
        let result = FITSessionCandidateClassifier.classify(
            sport: .running,
            sportDisplayName: "Running",
            isUniqueWithinFile: true,
            isExistingInLibrary: false,
            boundaryProblem: nil,
            isAmbiguous: false,
            overLimit: false,
            gpsRecordCount: 0
        )
        #expect(result.status == .noGPSRoute)
    }

    @Test func testUnknownSportIsReadyWithWarning() {
        let result = FITSessionCandidateClassifier.classify(
            sport: .unknownTreatedAsRunning,
            sportDisplayName: "Unknown",
            isUniqueWithinFile: true,
            isExistingInLibrary: false,
            boundaryProblem: nil,
            isAmbiguous: false,
            overLimit: false,
            gpsRecordCount: 5
        )
        #expect(result.status == .ready)
        #expect(result.detail?.contains("recognised sport") == true)
    }

    @Test func testRunningIsReadyWithoutDetail() {
        let result = FITSessionCandidateClassifier.classify(
            sport: .running,
            sportDisplayName: "Running",
            isUniqueWithinFile: true,
            isExistingInLibrary: false,
            boundaryProblem: nil,
            isAmbiguous: false,
            overLimit: false,
            gpsRecordCount: 5
        )
        #expect(result.status == .ready)
        #expect(result.detail == nil)
    }

    @Test func testReportLabelDoesNotTreatReadyAsImportedWhenCommitFailed() {
        let item = FITSessionImportItemResult(
            candidateID: "id",
            sourceIndex: 0,
            sessionName: "Run",
            status: .ready,
            importedWorkoutID: UUID()
        )
        #expect(item.reportLabel(commitFailed: true) == "Not saved")
        #expect(item.reportLabel(commitFailed: false) == "Imported")
        #expect(
            FITSessionImportItemResult(
                candidateID: "id",
                sourceIndex: 0,
                sessionName: "Run",
                status: .duplicate
            ).reportLabel(commitFailed: false) == "Already imported"
        )
    }
}
