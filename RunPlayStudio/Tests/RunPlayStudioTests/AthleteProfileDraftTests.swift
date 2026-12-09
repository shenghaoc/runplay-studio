import XCTest
import RunPlayCore
@testable import RunPlayStudio

/// The athlete-profile form rules, without rendering the settings view.
@MainActor
final class AthleteProfileDraftTests: XCTestCase {

    func testAgeEstimateUsesTheTanakaRuleFromCore() throws {
        var draft = AthleteProfileDraft()
        draft.birthYearText = "1990"
        let text = try XCTUnwrap(draft.maximumEstimateText(referenceYear: 2026))
        // Age 36: 208 − 0.7 × 36 = 182.8, shown rounded.
        XCTAssertTrue(text.contains("36"), text)
        XCTAssertTrue(text.contains("183"), text)
    }

    func testAMeasuredMaximumHidesTheEstimate() {
        var draft = AthleteProfileDraft()
        draft.birthYearText = "1990"
        draft.maximumHeartRateText = "190"
        XCTAssertNil(draft.maximumEstimateText(referenceYear: 2026))
    }

    func testAnImplausibleBirthYearHidesTheEstimate() {
        var draft = AthleteProfileDraft()
        draft.birthYearText = "1900"
        XCTAssertNil(draft.maximumEstimateText(referenceYear: 2026))
        draft.birthYearText = "2027"
        XCTAssertNil(draft.maximumEstimateText(referenceYear: 2026))
    }

    func testZonesMustAllParseAndStrictlyIncrease() {
        let saved: [Double] = [100, 120, 140, 160, 180]
        var draft = AthleteProfileDraft()
        XCTAssertNil(draft.customZones(keeping: saved), "all blank clears the custom zones")

        draft.customZoneTexts = ["90", "110", "130", "150", "170"]
        XCTAssertEqual(draft.customZones(keeping: saved), [90, 110, 130, 150, 170])

        draft.customZoneTexts = ["90", "110", "110", "150", "170"]
        XCTAssertEqual(draft.customZones(keeping: saved), saved, "equal bounds keep the saved zones")

        draft.customZoneTexts = ["90", "", "130", "150", "170"]
        XCTAssertEqual(draft.customZones(keeping: saved), saved, "partial input keeps the saved zones")
    }

    func testAProfileRoundTripsThroughTheForm() {
        let profile = AthleteProfile(
            birthYear: 1985,
            restingHeartRateBPM: 52,
            maximumHeartRateBPM: 188,
            customZoneLowerBoundsBPM: [100, 120, 140, 160, 175],
            trimpCoefficientProfile: .standardFemale
        )
        let draft = AthleteProfileDraft(profile: profile)
        XCTAssertEqual(draft.profile(keepingZonesOf: AthleteProfile()), profile)
    }
}
