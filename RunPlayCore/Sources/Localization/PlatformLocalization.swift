import Foundation

// The former Platform strings live in Core's String Catalog
// (`RunPlayCore/Localization/Localizable.xcstrings`) and resolve exactly as
// `coreLocalized` does: English source text as the key, interpolate only
// `String` and integer values, and write the plural English form for counts.

/// Resolves a former Platform string in the app's language, or in `locale`'s
/// language when one is given (exports and tests that pin a language).
func platformLocalized(_ keyAndValue: String.LocalizationValue, locale: Locale? = nil) -> String {
    coreLocalized(keyAndValue, locale: locale)
}
