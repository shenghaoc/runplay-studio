import Foundation
import FoundationModels

/// Reads a search sentence. The app uses ``onDevice``; a test passes its own
/// `read`.
struct PlainWordReader {
    /// Whether to offer the search at all. A view that reads this updates
    /// when the model becomes available.
    var isAvailable: () -> Bool
    /// The sentence and the names of the user's tags.
    var read: (String, [String]) async throws -> PlainWordReading

    /// Apple's on-device model. Nothing leaves the Mac.
    static let onDevice = PlainWordReader(
        isAvailable: { SystemLanguageModel.default.isAvailable && SystemLanguageModel.default.supportsLocale() },
        read: { try await OnDevicePlainWordReading.read($0, tagNames: $1, locale: .current) }
    )
}

/// The app reads the fixed words itself. The on-device model reads only the
/// rest: dates, numbers and names. Its first request copies the phrase of each
/// topic, and a phrase that the sentence does not hold is dropped, so the
/// model cannot add a condition. Then one short request reads each phrase, all
/// at the same time.
nonisolated enum OnDevicePlainWordReading {
    static func read(_ sentence: String, tagNames: [String], locale: Locale) async throws -> PlainWordReading {
        var text = PlainWordText(sentence)
        var reading = PlainWordLexicon.read(&text, tagNames: tagNames)
        guard PlainWordLexicon.hasContent(text.rest) else { return reading }

        let isChinese = sentence.unicodeScalars.contains { $0.properties.isIdeographic }
        let examples = isChinese ? PlainWordExamples.chinese : .english
        let copied = try await ask(
            text.rest,
            """
            Copy phrases from a search sentence about a runner's saved runs. Copy each phrase exactly, together with \
            words that belong to it, such as over, under or since. Do not translate. A field stays empty when the \
            sentence does not say it, and most fields stay empty.
            """,
            examples.phrases,
            locale: locale
        )
        // Dates and numbers claim their words first, so "marathon" is not a
        // name. A phrase counts only once, in the user's own spelling.
        func said(_ phrase: String) -> String? {
            guard PlainWordLexicon.hasContent(phrase), let range = text.ranges(of: phrase).first else { return nil }
            text.markRead(range)
            return text[range]
        }
        var when = said(copied.when)
        if when == nil, PlainWordLexicon.hasContent(copied.when), let range = text.rangeAcrossReadParts(of: copied.when) {
            text.markRead(range)
            when = isChinese ? copied.when.filter { !$0.isWhitespace } : copied.when
        }
        let pace = said(copied.pace)
        let distance = said(copied.distance)
        var duration = said(copied.duration)
        if duration == nil, let range = PlainWordLexicon.duration(in: text) {
            text.markRead(range)
            duration = text[range]
        }
        reading.otherWords = [said(copied.name)].compactMap { $0?.replacing(/(?:附近|周边|周邊)$/, with: "") }

        async let whenReading = ask(when, "Read a date or period. \(copy)", examples.when, locale: locale)
        async let paceReading = ask(pace, "Read a running pace. \(copy)", examples.pace, locale: locale)
        async let distanceReading = ask(distance, "Read a distance. \(exactly) \(copy)", examples.distance, locale: locale)
        async let durationReading = ask(duration, "Read the time that a run took. \(copy)", examples.duration, locale: locale)
        reading.when = try await whenReading?.withYear(saidIn: when ?? "")
        reading.pace = try await paceReading
        reading.distance = try await distanceReading?.withRange(saidIn: distance ?? "") ?? reading.distance
        reading.duration = try await durationReading?.withHours(saidIn: duration ?? "")
        return reading
    }

    private static let copy = "Copy the numbers of the phrase. Do not calculate."
    private static let exactly = "The comparison is exactly, unless the phrase has a word for more, less or a range."

    private static func ask<Reading: Generable & Sendable>(
        _ phrase: String?, _ task: String, _ examples: [PlainWordExamples.Example<Reading>], locale: Locale
    ) async throws -> Reading? {
        guard let phrase else { return nil }
        return try await ask(phrase, task, examples, locale: locale) as Reading
    }

    private static func ask<Reading: Generable & Sendable>(
        _ text: String, _ task: String, _ examples: [PlainWordExamples.Example<Reading>], locale: Locale
    ) async throws -> Reading {
        try Task.checkCancellation()
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: Instructions {
            localeInstructions(for: locale)
            task
            "Examples:"
            for example in examples {
                example.sentence
                example.reading
            }
        })
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 500)
        return try await session.respond(to: text, generating: Reading.self, options: options).content
    }

    /// The wording that Apple trained the model on. Apple's documentation
    /// says to leave it out for US English.
    private static func localeInstructions(for locale: Locale) -> String {
        Locale.Language(identifier: "en_US").isEquivalent(to: locale.language)
            ? "" : "The person's locale is \(locale.identifier)."
    }
}

extension PlainWordReading.Distance {
    /// The model sometimes changes the first number of a range. When the
    /// phrase has two numbers, those count.
    nonisolated func withRange(saidIn phrase: String) -> Self {
        let numbers = PlainWordText.fold(phrase).matches(of: /[0-9]+(?:\.[0-9]+)?/).compactMap { Double($0.output) }
        guard comparison == .between, numbers.count == 2 else { return self }
        var result = self
        (result.value, result.upperValue) = (numbers[0], numbers[1])
        return result
    }
}

extension PlainWordReading.Duration {
    /// The model sometimes reads "two hours" as two minutes. A phrase that
    /// names only hours has its number in the hours.
    nonisolated func withHours(saidIn phrase: String) -> Self {
        let phrase = PlainWordText.fold(phrase)
        guard phrase.contains(/hour|hr|小时/), !phrase.contains(/min|分|half|半/) else { return self }
        func corrected(_ clock: PlainWordReading.Clock) -> PlainWordReading.Clock {
            clock.hours == 0 && (1..<24).contains(clock.minutes) ? .init(hours: clock.minutes, minutes: 0, seconds: 0) : clock
        }
        return Self(comparison: comparison, value: corrected(value), upperValue: corrected(upperValue))
    }
}

extension PlainWordReading.When {
    /// The model sometimes drops a four-digit year or invents one. The years
    /// in the phrase count.
    nonisolated func withYear(saidIn phrase: String) -> Self {
        let years = PlainWordText.fold(phrase).matches(of: /[0-9]+/)
            .compactMap { Int($0.output) }.filter { (1_900...2_099).contains($0) }
        var result = self
        if !years.contains(date.year) { result.date.year = 0 }
        if !years.contains(endDate.year) { result.endDate.year = 0 }
        // Two months are a range, not "the last months".
        if date.month > 0, endDate.month > 0 { result.kind = .fromDateToDate }
        guard years.count == 1, let year = years.first else { return result }
        switch result.kind {
        case .sinceDate, .beforeDate, .onDate:
            result.date.year = year
        case .fromDateToDate:
            // A date without a year takes it from the other date.
            if result.date.year == 0, result.endDate.year == 0 { result.endDate.year = year }
        case .lastDays, .lastWeeks, .lastMonths, .lastYears:
            break
        }
        return result
    }
}
