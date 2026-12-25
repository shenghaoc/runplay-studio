import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct RunPhotoImportOutcomeTests {
    @Test func testAllPhotosPlacedNeedsNoNotice() {
        var outcome = RunPhotoImportOutcome()
        outcome.addedCount = 3

        #expect(!outcome.needsNotice)
        #expect(!outcome.isEmpty)
    }

    @Test func testAnEmptyOutcomeIsEmpty() {
        #expect(RunPhotoImportOutcome().isEmpty)
        #expect(!RunPhotoImportOutcome().needsNotice)
    }

    /// Each reason has its own sentence, and the message says that the app
    /// did not guess a place.
    @Test func testEveryReasonIsNamed() {
        var outcome = RunPhotoImportOutcome()
        outcome.addedCount = 2
        outcome.notPlaced = [
            .noLocationOrTime: 1, .farFromRoute: 2, .outsideRunTime: 3,
            .farFromRouteAndOutsideRunTime: 4, .timeZoneUnknown: 5,
        ]
        outcome.unreadableCount = 6

        let lines = outcome.message.components(separatedBy: "\n")

        #expect(outcome.needsNotice)
        #expect(outcome.notPlacedCount == 15)
        #expect(outcome.title == "2 photos added")
        #expect(lines == [
            "1 photo has no GPS position and no capture time.",
            "4 photos were taken away from the route and not during the run.",
            "2 photos were taken away from the route and have no usable capture time.",
            "3 photos have no GPS position and were not taken during the run.",
            "5 photos have no GPS position, and their capture time has no time zone.",
            "6 items could not be read as images.",
            "A photo is placed only by its own GPS position or capture time.",
        ])
    }

    @Test func testNothingAddedHasItsOwnTitle() {
        var outcome = RunPhotoImportOutcome()
        outcome.unreadableCount = 1

        #expect(outcome.title == "No Photos Added")
        #expect(outcome.message == "1 item could not be read as an image.")
    }

    @Test func testASaveErrorIsShown() {
        var outcome = RunPhotoImportOutcome()
        outcome.saveError = "The library could not be written."

        #expect(outcome.needsNotice)
        #expect(outcome.title == "Photos Not Added")
        #expect(outcome.message == "The library could not be written.")
    }
}
