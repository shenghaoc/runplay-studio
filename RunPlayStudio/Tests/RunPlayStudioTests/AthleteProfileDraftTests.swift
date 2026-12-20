import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The athlete-profile form rules, without rendering the settings view.
@MainActor
@Suite struct AthleteProfileDraftTests {

    @Test func testAgeEstimateUsesTheTanakaRuleFromCore() throws {
        var draft = AthleteProfileDraft()
        draft.birthYearText = "1990"
        let text = try #require(draft.maximumEstimateText(referenceYear: 2026))
        // Age 36: 208 − 0.7 × 36 = 182.8, shown rounded.
        #expect(text.contains("36"), Comment(rawValue: text))
        #expect(text.contains("183"), Comment(rawValue: text))
    }

    @Test func testAMeasuredMaximumHidesTheEstimate() {
        var draft = AthleteProfileDraft()
        draft.birthYearText = "1990"
        draft.maximumHeartRateText = "190"
        #expect(draft.maximumEstimateText(referenceYear: 2026) == nil)
    }

    @Test func testAnImplausibleBirthYearHidesTheEstimate() {
        var draft = AthleteProfileDraft()
        draft.birthYearText = "1900"
        #expect(draft.maximumEstimateText(referenceYear: 2026) == nil)
        draft.birthYearText = "2027"
        #expect(draft.maximumEstimateText(referenceYear: 2026) == nil)
    }

    @Test func testABirthYearOutsideTheRangeIsRefusedOnSave() throws {
        var draft = AthleteProfileDraft()
        draft.restingHeartRateText = "50"
        for text in ["200", "1900", "2027", "abc"] {
            draft.birthYearText = text
            #expect(
                draft.savableProfile(keepingZonesOf: AthleteProfile(), referenceYear: 2026) == nil,
                "birth year \(text) must not be saved"
            )
            let error = try #require(draft.birthYearError(referenceYear: 2026), "no reason shown for \(text)")
            #expect(error.contains("1901"), Comment(rawValue: error))
            #expect(error.contains("2026"), Comment(rawValue: error))
        }
    }

    @Test func testTheRangeEndsAndABlankYearAreSaved() {
        var draft = AthleteProfileDraft()
        for (text, year) in [("1901", 1901), ("2026", 2026), (" 1990 ", 1990), ("", nil), ("  ", nil)] as [(String, Int?)] {
            draft.birthYearText = text
            #expect(draft.birthYearError(referenceYear: 2026) == nil, "birth year '\(text)'")
            #expect(
                draft.savableProfile(keepingZonesOf: AthleteProfile(), referenceYear: 2026)?.birthYear == year,
                "birth year '\(text)'"
            )
        }
        draft.birthYearText = ""
        #expect(draft.savableProfile(keepingZonesOf: AthleteProfile(), referenceYear: 2026) != nil)
    }

    @Test func testZonesMustAllParseAndStrictlyIncrease() {
        let saved: [Double] = [100, 120, 140, 160, 180]
        var draft = AthleteProfileDraft()
        #expect(draft.customZones(keeping: saved) == nil, "all blank clears the custom zones")

        draft.customZoneTexts = ["90", "110", "130", "150", "170"]
        #expect(draft.customZones(keeping: saved) == [90, 110, 130, 150, 170])

        draft.customZoneTexts = ["90", "110", "110", "150", "170"]
        #expect(draft.customZones(keeping: saved) == saved, "equal bounds keep the saved zones")

        draft.customZoneTexts = ["90", "", "130", "150", "170"]
        #expect(draft.customZones(keeping: saved) == saved, "partial input keeps the saved zones")
    }

    @Test func testAProfileRoundTripsThroughTheForm() {
        let profile = AthleteProfile(
            birthYear: 1985,
            restingHeartRateBPM: 52,
            maximumHeartRateBPM: 188,
            customZoneLowerBoundsBPM: [100, 120, 140, 160, 175],
            trimpCoefficientProfile: .standardFemale
        )
        let draft = AthleteProfileDraft(profile: profile)
        #expect(draft.profile(keepingZonesOf: AthleteProfile()) == profile)
    }
}
