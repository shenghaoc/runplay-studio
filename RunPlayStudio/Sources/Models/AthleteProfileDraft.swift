import Foundation
import RunPlayCore

/// The unsaved text of the athlete-profile settings form, and the rules that
/// turn it into an `AthleteProfile`.
///
/// The view owns only presentation. Parsing, the zone-order rule, and the
/// age-based maximum preview live here; the maximum itself comes from
/// `AthleteProfile.effectiveProfile(referenceYear:)`, the rule every
/// training-load pass uses.
struct AthleteProfileDraft: Equatable {
    var birthYearText = ""
    var restingHeartRateText = ""
    var maximumHeartRateText = ""
    var customZoneTexts: [String] = ["", "", "", "", ""]
    var coefficientProfile: AthleteProfile.TRIMPCoefficientProfile = .standardMale

    init() {}

    /// The form text for a saved profile.
    init(profile: AthleteProfile) {
        birthYearText = profile.birthYear.map(String.init) ?? ""
        restingHeartRateText = profile.restingHeartRateBPM
            .map { String(Int($0.rounded())) } ?? ""
        maximumHeartRateText = profile.maximumHeartRateBPM
            .map { String(Int($0.rounded())) } ?? ""
        customZoneTexts = profile.customZoneLowerBoundsBPM?
            .map { String(Int($0.rounded())) } ?? ["", "", "", "", ""]
        coefficientProfile = profile.trimpCoefficientProfile
    }

    /// The profile the form describes. Partial or malformed zone input keeps
    /// the zones of `saved`.
    func profile(keepingZonesOf saved: AthleteProfile) -> AthleteProfile {
        AthleteProfile(
            birthYear: Int(trimmedBirthYearText),
            restingHeartRateBPM: Self.parse(restingHeartRateText),
            maximumHeartRateBPM: Self.parse(maximumHeartRateText),
            customZoneLowerBoundsBPM: customZones(keeping: saved.customZoneLowerBoundsBPM),
            trimpCoefficientProfile: coefficientProfile
        )
    }

    /// Why the birth year cannot be saved, or `nil` when it can: a blank
    /// field, or a year that `AthleteProfile.isSupportedBirthYear` accepts.
    func birthYearError(referenceYear: Int) -> String? {
        if trimmedBirthYearText.isEmpty || supportedBirthYear(referenceYear: referenceYear) != nil {
            return nil
        }
        let earliest = AthleteProfile.earliestSupportedBirthYear
        // The years are plain numbers, not grouped like a count.
        return studioLocalized("Enter a birth year from \(String(earliest)) to \(String(referenceYear)), or leave it blank.")
    }

    /// The profile Update Profile saves, or `nil` when a field refuses it.
    func savableProfile(keepingZonesOf saved: AthleteProfile, referenceYear: Int) -> AthleteProfile? {
        guard birthYearError(referenceYear: referenceYear) == nil else { return nil }
        return profile(keepingZonesOf: saved)
    }

    /// The entered birth year when the age estimate accepts it.
    private func supportedBirthYear(referenceYear: Int) -> Int? {
        guard let year = Int(trimmedBirthYearText),
              AthleteProfile.isSupportedBirthYear(year, referenceYear: referenceYear) else { return nil }
        return year
    }

    private var trimmedBirthYearText: String {
        birthYearText.trimmingCharacters(in: .whitespaces)
    }

    /// The five custom zone lower bounds, `nil` when every field is blank,
    /// or `saved` unless all five parse and strictly increase.
    func customZones(keeping saved: [Double]?) -> [Double]? {
        if customZoneTexts.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return nil
        }
        let values = customZoneTexts.map { Self.parse($0) }
        guard values.allSatisfy({ $0 != nil }),
              let bounds = values.compactMap({ $0 }) as [Double]?,
              zip(bounds, bounds.dropFirst()).allSatisfy({ $0 < $1 }) else {
            return saved
        }
        return bounds
    }

    /// The age-estimate preview shown under the athlete fields: only when no
    /// measured maximum is entered and the birth year is one the save path
    /// accepts.
    func maximumEstimateText(referenceYear: Int) -> String? {
        if let measured = Self.parse(maximumHeartRateText), measured > 0 {
            return nil
        }
        guard let year = supportedBirthYear(referenceYear: referenceYear) else { return nil }
        let effective = AthleteProfile(birthYear: year)
            .effectiveProfile(referenceYear: referenceYear)
        guard effective.maximumHeartRateOrigin == .ageEstimate,
              let age = effective.ageYearsUsed else { return nil }
        let estimate = Int(effective.maximumHeartRateBPM.rounded())
        return studioLocalized("Estimated maximum from age \(age): \(estimate) bpm (Tanaka) — entering a measured value is the upgrade.")
    }

    /// A finite number from trimmed text, or `nil` for blank or invalid text.
    static func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let value = Double(trimmed), value.isFinite else {
            return nil
        }
        return value
    }
}
