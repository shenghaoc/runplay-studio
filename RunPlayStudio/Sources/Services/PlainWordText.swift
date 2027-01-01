import Foundation

/// A search sentence and the parts of it that are already read.
///
/// Matching ignores case, character width and the difference between
/// Traditional and Simplified Chinese. A match gives back the user's own
/// spelling.
nonisolated struct PlainWordText {
    private let original: [Character]
    private let folded: [Character]
    private var isRead: [Bool]
    private var isNegated: Set<Int> = []

    init(_ sentence: String) {
        original = Array(sentence)
        folded = original.map(Self.fold)
        isRead = original.map { _ in false }
    }

    /// One character stays one character, so positions match the original.
    private static func fold(_ character: Character) -> Character {
        let text = String(character)
        let simplified = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
        let folded = simplified.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        return folded.count == 1 ? folded[folded.startIndex] : character
    }

    static func fold(_ text: String) -> String {
        String(text.map(fold))
    }

    /// Where `phrase` stands in the part that is not read yet. A Latin phrase
    /// must be a whole word.
    func ranges(of phrase: String) -> [Range<Int>] {
        let phrase = phrase.map(Self.fold)
        guard !phrase.isEmpty, phrase.count <= folded.count else { return [] }
        return (0...(folded.count - phrase.count)).compactMap { start in
            let range = start..<(start + phrase.count)
            guard folded[range].elementsEqual(phrase), !isRead[range].contains(true),
                  !joinsWord(at: range.lowerBound), !joinsWord(at: range.upperBound) else { return nil }
            return range
        }
    }

    /// Where `phrase` stands when the read parts are left out, as in "November
    /// to February" for "November last year to February this year".
    func rangeAcrossReadParts(of phrase: String) -> Range<Int>? {
        let phrase = phrase.filter { !$0.isWhitespace }.map(Self.fold)
        let unread = folded.indices.filter { !isRead[$0] && !folded[$0].isWhitespace }
        guard !phrase.isEmpty, phrase.count <= unread.count else { return nil }
        for start in 0...(unread.count - phrase.count) {
            let positions = unread[start..<(start + phrase.count)]
            let range = positions[start]..<(positions[start + phrase.count - 1] + 1)
            if positions.map({ folded[$0] }) == phrase, !joinsWord(at: range.lowerBound), !joinsWord(at: range.upperBound) {
                return range
            }
        }
        return nil
    }

    /// Whether a Latin word or a number runs across `position`.
    private func joinsWord(at position: Int) -> Bool {
        guard position > 0, position < folded.count else { return false }
        return [folded[position - 1], folded[position]].allSatisfy {
            ($0.isLetter || $0.isNumber) && !$0.unicodeScalars.contains(where: \.properties.isIdeographic)
        }
    }

    /// The user's own spelling of a part.
    subscript(range: Range<Int>) -> String { String(original[range]) }

    mutating func markRead(_ range: Range<Int>, isNegated negated: Bool = false) {
        for index in range { isRead[index] = true }
        if negated { isNegated.formUnion(range) }
    }

    /// Whether the read part at `position` was negated.
    func isNegated(at position: Int) -> Bool { isNegated.contains(position) }

    /// The folded text before a position, and after it. Each character that
    /// is read shows as U+FFFC.
    func text(before position: Int) -> String { text(in: 0..<position) }
    func text(after position: Int) -> String { text(in: position..<folded.count) }

    private func text(in range: Range<Int>) -> String {
        String(range.map { isRead[$0] ? "\u{FFFC}" : folded[$0] })
    }

    /// The part that is not read yet, for the model. Digits and Latin letters
    /// have normal width.
    var rest: String {
        var rest = ""
        for index in original.indices {
            if !isRead[index] {
                rest += String(original[index]).folding(options: .widthInsensitive, locale: nil)
            } else if rest.last != " " {
                rest += " "
            }
        }
        return rest.trimmingCharacters(in: .whitespaces)
    }
}
