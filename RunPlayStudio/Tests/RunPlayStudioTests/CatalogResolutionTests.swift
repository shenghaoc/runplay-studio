import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// Every String Catalog key resolves in every shipped language through the
/// compiled tables the app actually reads.
///
/// `StringCatalogTranslationTests` proves the catalogs are translated; this
/// proves the build turned them into tables Foundation resolves: each module's
/// resource bundle has an `.lproj` per language, and looking a key up there
/// returns the catalog's translation instead of falling back to the key.
@Suite struct CatalogResolutionTests {
    private struct Module {
        let name: String
        let bundle: Bundle
    }

    private var modules: [Module] {
        [
            Module(name: "RunPlayCore", bundle: CoreLocalization.bundle),
            Module(name: "RunPlayStudio", bundle: StudioLocalization.bundle),
        ]
    }

    private static let translatedLanguages = ["zh-Hans", "zh-Hant"]
    private static let missing = "\u{1}missing\u{1}"

    @Test func testEveryKeyResolvesInEveryChineseLocalization() throws {
        for module in modules {
            let catalog = try Self.catalog(named: module.name)
            for language in Self.translatedLanguages {
                let tables = try Self.tables(in: module.bundle, language: language)
                var unresolved: [String] = []
                var mismatched: [String] = []
                for (key, entry) in catalog {
                    guard entry.needsTranslation else { continue }
                    let resolved = tables.localizedString(forKey: key, value: Self.missing, table: "Localizable")
                    if resolved == Self.missing {
                        unresolved.append(key)
                    } else if let expected = entry.value(for: language), resolved != expected {
                        mismatched.append("\(key) → \(resolved) (catalog: \(expected))")
                    }
                }
                #expect(
                    unresolved.isEmpty,
                    "\(module.name) \(language): \(unresolved.count) keys do not resolve, e.g. \(unresolved.sorted().prefix(5))"
                )
                #expect(
                    mismatched.isEmpty,
                    "\(module.name) \(language): compiled value differs from the catalog: \(mismatched.prefix(5))"
                )
            }
        }
    }

    /// English needs a table entry only where the key is not its own English:
    /// semantic keys and plural variants.
    @Test func testEnglishEntriesResolveForSemanticAndPluralKeys() throws {
        for module in modules {
            let catalog = try Self.catalog(named: module.name)
            let english = try Self.tables(in: module.bundle, language: "en")
            for (key, entry) in catalog where entry.hasEnglishEntry {
                let resolved = english.localizedString(forKey: key, value: Self.missing, table: "Localizable")
                #expect(resolved != Self.missing, "\(module.name) en: \(key)")
            }
        }
    }

    @Test func testPluralVariantsPickTheRightForm() {
        let english = Locale(identifier: "en_US")
        let simplified = Locale(identifier: "zh-Hans_CN")
        let traditional = Locale(identifier: "zh-Hant_TW")
        #expect(studioLocalized("\(1) runs", locale: english) == "1 run")
        #expect(studioLocalized("\(3) runs", locale: english) == "3 runs")
        #expect(studioLocalized("\(1) runs", locale: simplified) == "1 次跑步")
        #expect(studioLocalized("\(3) runs", locale: traditional) == "3 次跑步")
        // Two counts in one sentence use catalog substitutions.
        #expect(
            studioLocalized("Corrected \(1) runs; \(0) runs needed no change.", locale: english) == "Corrected 1 run; 0 runs needed no change."
        )
        #expect(
            studioLocalized("Corrected \(1) runs; \(1) runs needed no change.", locale: english) == "Corrected 1 run; 1 run needed no change."
        )
        #expect(studioLocalized("\(1) runs on \(2) routes", locale: english) == "1 run on 2 routes")
        #expect(studioLocalized("\(3) runs on \(1) routes", locale: english) == "3 runs on 1 route")
        #expect(studioLocalized("\(3) runs on \(2) routes", locale: simplified) == "3 次跑步，分布在 2 条路线上")
        #expect(
            DisplayFormatter.formatCadence(180, locale: english) == "180 spm"
        )
    }

    @Test func testDefaultLookupsFollowTheProcessLanguage() {
        // The test host runs in English: the default path returns English text.
        #expect(studioLocalized("\(2) runs") == "2 runs")
        #expect(WorkoutRouteColorMode.pace.displayName == "Pace")
    }

    // MARK: - Catalog reading

    private struct Entry {
        let needsTranslation: Bool
        let hasEnglishEntry: Bool
        private let values: [String: String]

        init(json: [String: Any]) {
            let extraction = json["extractionState"] as? String
            needsTranslation = (json["shouldTranslate"] as? Bool) != false && extraction != "stale"
            let localizations = json["localizations"] as? [String: Any] ?? [:]
            hasEnglishEntry = localizations["en"] != nil
            var values: [String: String] = [:]
            for (language, payload) in localizations {
                guard let payload = payload as? [String: Any],
                      let unit = payload["stringUnit"] as? [String: Any],
                      payload["variations"] == nil,
                      payload["substitutions"] == nil,
                      let value = unit["value"] as? String
                else { continue }
                values[language] = value
            }
            self.values = values
        }

        func value(for language: String) -> String? { values[language] }
    }

    private static func catalog(named module: String, filePath: StaticString = #filePath) throws -> [String: Entry] {
        let url = URL(filePath: "\(filePath)")
            .deletingLastPathComponent() // CatalogResolutionTests.swift
            .deletingLastPathComponent() // RunPlayStudioTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // RunPlayStudio
            .appendingPathComponent(module)
            .appendingPathComponent("Localization/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: Any])
        var entries: [String: Entry] = [:]
        for (key, value) in strings {
            entries[key] = Entry(json: value as? [String: Any] ?? [:])
        }
        #expect(!entries.isEmpty, "\(module) catalog is empty")
        return entries
    }

    /// One language's compiled tables, opened as a bundle so lookups use
    /// Foundation's own `.strings` / `.stringsdict` reading.
    private static func tables(in bundle: Bundle, language: String) throws -> Bundle {
        let url = try #require(
            bundle.url(forResource: language, withExtension: "lproj"),
            "\(bundle.bundleURL.lastPathComponent) has no \(language).lproj"
        )
        return try #require(Bundle(url: url))
    }
}
