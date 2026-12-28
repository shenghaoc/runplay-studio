import Evaluations
import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Measures how well Apple's real on-device model reads sentences, with
/// Apple's Evaluations framework. The test report holds the result of each
/// sentence.
///
/// Env-gated (RUNPLAY_PLAIN_WORD_MODEL=1); never runs in CI. Run it again after
/// a change to the fixed words, instructions or examples, or for a new model.
@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["RUNPLAY_PLAIN_WORD_MODEL"] == "1",
        "Set RUNPLAY_PLAIN_WORD_MODEL=1 to ask the on-device model"
    )
)
struct PlainWordModelTests {
    @Test(.evaluates(PlainWordEvaluation(name: "Plain words, English", sentences: PlainWordSentences.english)))
    func testEnglish() { check() }

    @Test(.evaluates(PlainWordEvaluation(name: "Plain words, Chinese", sentences: PlainWordSentences.chinese)))
    func testChinese() { check() }

    /// The sentences that the page shows after a sentence it cannot read.
    @Test(.evaluates(PlainWordEvaluation(name: "Plain words, shown examples", sentences: PlainWordSentences.shownExamples)))
    func testShownExamples() { check() }

    private func check() {
        let result = EvaluationContext.current.result
        print(result.groupedSummary)
        #expect(result.aggregateValue(.mean(of: PlainWordEvaluation.isRight)) >= 0.9)
        #expect(!result.errors.hasFailures)
    }
}

nonisolated struct PlainWordEvaluation: Evaluation {
    static let isRight = Metric("Right")
    static let seconds = Metric("Seconds")

    let name: String
    let sentences: [PlainWordSentence]

    var dataset: ArrayLoader<PlainWordSentence> { ArrayLoader(samples: sentences) }

    func subject(from sample: PlainWordSentence) async throws -> ModelSubject<PlainWordAnswer> {
        let start = ContinuousClock.now
        let reading = try await OnDevicePlainWordReading.read(
            sample.input, tagNames: PlainWordSentences.tags.map(\.name), locale: Locale(identifier: sample.locale)
        )
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        let query = PlainWordQuery(
            reading, tags: PlainWordSentences.tags, now: PlainWordSearchTests.now, calendar: PlainWordSearchTests.utc
        )
        return ModelSubject(value: PlainWordAnswer(
            text: query?.searchText ?? "", filter: query?.filter ?? .default, sort: query?.sort, seconds: seconds
        ))
    }

    var evaluators: Evaluators {
        Evaluator { sample, subject in
            let isRight = sample.expected?.saysTheSame(as: subject.value) == true
            print("PLAIN WORDS | \(isRight ? "right" : "WRONG") | \(subject.value.seconds) | \(sample.input) | \(isRight ? "" : "\(subject.value)")")
            return isRight ? Self.isRight.passing() : Self.isRight.failing(rationale: "\(subject.value)")
        }
        Evaluator { _, subject in Self.seconds.scoring(subject.value.seconds) }
    }

    func aggregateMetrics(using aggregator: inout MetricsAggregator) {
        aggregator.computeMean(of: Self.isRight)
        aggregator.computeMedian(of: Self.seconds)
        aggregator.computeMaximum(of: Self.seconds)
    }
}

/// The search that a sentence gives, and how long the reading took.
nonisolated struct PlainWordAnswer: Codable, Sendable {
    var text = ""
    var filter = WorkoutLibraryFilter()
    var sort: WorkoutLibrarySort?
    var seconds = 0.0

    func saysTheSame(as other: Self) -> Bool {
        (text, filter, sort) == (other.text, other.filter, other.sort)
    }
}

nonisolated struct PlainWordSentence: SampleProtocol {
    var input: String
    var locale: String
    var expected: PlainWordAnswer?
}
