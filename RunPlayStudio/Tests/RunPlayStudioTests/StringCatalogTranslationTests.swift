import Foundation
import Testing

/// Every live key of the three String Catalogs is ready to ship: a translated,
/// non-blank `zh-Hans` and `zh-Hant` value whose placeholders match the English,
/// plural forms included, and no English text left in state `new`.
///
/// The test reads the catalogs in the source tree. It cannot see whether they
/// hold the keys that the source uses; the CI step "Check String Catalog keys"
/// compares them with the strings that the compiler extracted.
@Suite struct StringCatalogTranslationTests {
    @Test(arguments: [
        "RunPlayCore/Localization/Localizable.xcstrings",
        "RunPlayStudio/Localization/Localizable.xcstrings",
        "RunPlayStudio/QuickLookExtension/Localization/Localizable.xcstrings",
    ])
    func testEveryLiveKeyIsTranslated(path: String) throws {
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: Self.repositoryRoot.appending(path: path)))
        let problems = catalog.strings
            .filter { $0.value.isLive }
            .sorted { $0.key < $1.key }
            .flatMap { key, entry in entry.problems(key: key).map { "\(key.debugDescription): \($0)" } }
        #expect(problems.isEmpty, "\(path):\n\(problems.joined(separator: "\n"))")
    }

    private static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent() // StringCatalogTranslationTests.swift
        .deletingLastPathComponent() // RunPlayStudioTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // RunPlayStudio
}

// MARK: - The .xcstrings format

private struct Catalog: Decodable {
    let strings: [String: Entry]
}

private struct Entry: Decodable {
    let extractionState: String?
    let shouldTranslate: Bool?
    let localizations: [String: Localization]?

    var isLive: Bool { shouldTranslate != false && extractionState != "stale" }

    func problems(key: String) -> [String] {
        let english = localizations?["en"]
        // A key without an English entry is its own English.
        let forms = english?.forms ?? []
        let expected = forms.last?.placeholders ?? Placeholder.all(in: key)
        var problems: [String] = []
        if english?.units.contains(where: { $0.state == "new" }) == true {
            problems.append("the English is in state \"new\"")
        }
        // A singular may spell its count ("One run"), so it may drop a
        // placeholder, but it may not add one.
        for form in forms where !Set(form.placeholders).isSubset(of: expected) {
            problems.append("en \(form.name) has placeholders that the last form does not have")
        }
        for language in ["zh-Hans", "zh-Hant"] {
            guard let translation = localizations?[language], !translation.units.isEmpty else {
                problems.append("no \(language)")
                continue
            }
            if translation.units.contains(where: { $0.state != "translated" }) {
                problems.append("\(language) is not in state \"translated\"")
            }
            if translation.units.contains(where: { $0.value.allSatisfy(\.isWhitespace) }) {
                problems.append("\(language) is blank")
            }
            problems += translation.partProblems(english: english).map { "\(language) \($0)" }
            for form in translation.forms where form.placeholders != expected {
                problems.append("\(language) \(form.name) has placeholders \(form.placeholders), the English has \(expected)")
            }
        }
        return problems
    }
}

/// One language of a key, or one plural or device case of it.
private struct Localization: Decodable {
    struct Unit: Decodable {
        let state: String
        let value: String

        /// The placeholders of a plural part other than `%arg`.
        var placeholdersBesideCount: [Placeholder] {
            Placeholder.all(in: value.replacing("%arg", with: ""))
        }
    }

    struct Form {
        let name: String
        let placeholders: [Placeholder]
    }

    let stringUnit: Unit?
    /// By kind ("plural", "device"), then by case ("one", "other").
    let variations: [String: [String: Localization]]?
    /// The parts that `%#@name@` stands for, each with its own plural forms.
    let substitutions: [String: Localization]?
    let argNum: Int?
    let formatSpecifier: String?

    /// The variations in key order, which puts the plural "other" after "one".
    private var cases: [(name: String, localization: Localization)] {
        (variations ?? [:]).values.flatMap { $0.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } }
    }

    /// Every string of this language.
    var units: [Unit] {
        [stringUnit].compactMap(\.self) + cases.flatMap(\.localization.units)
            + (substitutions ?? [:]).values.flatMap(\.units)
    }

    /// Each plural part must have its count, `%arg`, and the same other
    /// placeholders as the last form of the English part.
    func partProblems(english: Localization?) -> [String] {
        (substitutions ?? [:]).sorted { $0.key < $1.key }.flatMap { name, part in
            let expected = english?.substitutions?[name]?.units.last?.placeholdersBesideCount ?? []
            return part.units.flatMap { unit -> [String] in
                let own = unit.placeholdersBesideCount
                return (unit.value.contains("%arg") ? [] : ["plural part \(name) has no count (%arg)"])
                    + (own == expected ? [] : ["plural part \(name) has placeholders \(own), the English has \(expected)"])
            }
        }
    }

    /// The placeholders of each complete sentence of this language.
    var forms: [Form] {
        let own = stringUnit.map { Form(name: "text", placeholders: Placeholder.all(in: $0.value, substitutions: substitutions ?? [:])) }
        return [own].compactMap(\.self) + cases.flatMap { name, localization in
            localization.forms.map { Form(name: name, placeholders: $0.placeholders) }
        }
    }
}

/// One format argument: its position and the kind of value it prints. `%d`,
/// `%ld` and `%lld` print the same integer, so they are one kind.
private struct Placeholder: Hashable, Comparable, CustomStringConvertible {
    let position: Int
    let kind: String

    var description: String { "%\(position)$\(kind)" }

    static func < (lhs: Self, rhs: Self) -> Bool { (lhs.position, lhs.kind) < (rhs.position, rhs.kind) }

    init(position: Int, conversion: Substring) {
        self.position = position
        kind = switch conversion.last {
        case "d", "D", "i", "u", "U": "integer"
        case "a", "A", "e", "E", "f", "F", "g", "G": "float"
        default: String(conversion.suffix(1))
        }
    }

    /// The placeholders of `text` in argument order. A translation may reorder
    /// them with positions such as `%2$@`, so the order in the text is ignored.
    static func all(in text: String, substitutions: [String: Localization] = [:]) -> [Placeholder] {
        let pattern = /%(?:%|#@(?<name>\w+)@|(?:(?<position>\d+)\$)?[-+#0]*\d*(?:\.\d+)?(?<conversion>(?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfFeEgGaAcCsSp]))/
        var next = 1
        return text.matches(of: pattern).compactMap { match -> Placeholder? in
            if let name = match.name {
                let substitution = substitutions[String(name)]
                return Placeholder(position: substitution?.argNum ?? 0, conversion: substitution?.formatSpecifier?[...] ?? "missing")
            }
            guard let conversion = match.conversion else { return nil }
            let position = match.position.flatMap { Int($0) } ?? next
            next += 1
            return Placeholder(position: position, conversion: conversion)
        }.sorted()
    }
}
