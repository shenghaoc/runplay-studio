import Foundation
import Testing
@testable import RunPlayCore

@Suite struct AthleteProfileTests {

    // MARK: - Effective profile derivation

    @Test func testMeasuredMaximumWinsAndIsDisclosed() {
        let profile = AthleteProfile(
            birthYear: 1980,
            restingHeartRateBPM: 55,
            maximumHeartRateBPM: 192
        )
        let effective = profile.effectiveProfile(referenceYear: 2026)
        #expect(effective.maximumHeartRateBPM == 192)
        #expect(effective.maximumHeartRateOrigin == .measured)
        #expect(effective.restingHeartRateBPM == 55)
        #expect(effective.ageYearsUsed == nil)
    }

    @Test func testTanakaEstimateFromBirthYear() {
        let profile = AthleteProfile(birthYear: 1986)
        let effective = profile.effectiveProfile(referenceYear: 2026)
        // Age 40: 208 - 0.7 × 40 = 180.
        #expect(abs(effective.maximumHeartRateBPM - 180) <= 1e-12)
        #expect(effective.maximumHeartRateOrigin == .ageEstimate)
        #expect(effective.ageYearsUsed == 40)
        #expect(effective.restingHeartRateBPM == AthleteProfile.defaultRestingHeartRateBPM)
    }

    @Test func testAStoredBirthYearOutsideTheRangeIsIgnored() {
        // A year such as 200 gave age 1,826 and a maximum of −1,070.2 bpm;
        // a future year gave age 0. Both now read as no birth year.
        let population = AthleteProfile().effectiveProfile(referenceYear: 2026)
        for year in [200, 1900, 2027] {
            let effective = AthleteProfile(birthYear: year).effectiveProfile(referenceYear: 2026)
            #expect(effective == population, "birth year \(year)")
        }
    }

    @Test func testTheRangeEndsKeepTheAgeEstimate() {
        let oldest = AthleteProfile(birthYear: 1901).effectiveProfile(referenceYear: 2026)
        #expect(oldest.maximumHeartRateBPM == 208.0 - 0.7 * 125.0)
        #expect(oldest.maximumHeartRateOrigin == .ageEstimate)
        #expect(oldest.ageYearsUsed == 125)

        let newest = AthleteProfile(birthYear: 2026).effectiveProfile(referenceYear: 2026)
        #expect(newest.maximumHeartRateBPM == 208.0)
        #expect(newest.maximumHeartRateOrigin == .ageEstimate)
        #expect(newest.ageYearsUsed == 0)
    }

    @Test func testPopulationDefaultWithoutAgeOrMaximum() {
        let effective = AthleteProfile().effectiveProfile(referenceYear: 2026)
        #expect(effective.maximumHeartRateBPM == AthleteProfile.defaultMaximumHeartRateBPM)
        #expect(effective.maximumHeartRateOrigin == .populationDefault)
        #expect(effective.ageYearsUsed == nil)
    }

    @Test func testDefaultZonesAreFractionsOfMaximum() {
        let effective = AthleteProfile(maximumHeartRateBPM: 190)
            .effectiveProfile(referenceYear: 2026)
        #expect(effective.zoneLowerBoundsBPM.count == 5)
        #expect(effective.zoneLowerBoundsBPM[0] == 0)
        #expect(effective.zoneLowerBoundsBPM[1] == 114)  // 0.60 × 190
        #expect(effective.zoneLowerBoundsBPM[2] == 133)  // 0.70 × 190
        #expect(effective.zoneLowerBoundsBPM[3] == 152)  // 0.80 × 190
        #expect(effective.zoneLowerBoundsBPM[4] == 171)  // 0.90 × 190
    }

    @Test func testCustomZonesWinWhenWellFormed() {
        let custom: [Double] = [0, 110, 130, 150, 170]
        let effective = AthleteProfile(
            maximumHeartRateBPM: 190,
            customZoneLowerBoundsBPM: custom
        ).effectiveProfile(referenceYear: 2026)
        #expect(effective.zoneLowerBoundsBPM == custom)
    }

    @Test func testMalformedCustomZonesFallBackToDerived() {
        let rows: [(label: String, bounds: [Double])] = [
            ("boundary: two equal adjacent bounds", [0, 110, 110, 150, 170]),
            ("partition: wrong count", [0, 110, 130, 150]),
        ]
        for row in rows {
            let effective = AthleteProfile(
                maximumHeartRateBPM: 190,
                customZoneLowerBoundsBPM: row.bounds
            ).effectiveProfile(referenceYear: 2026)
            #expect(effective.zoneLowerBoundsBPM == [0, 114, 133, 152, 171], Comment(rawValue: row.label))
        }
    }

    @Test func testDegenerateRestingClampedBelowMaximum() {
        let effective = AthleteProfile(
            restingHeartRateBPM: 200,
            maximumHeartRateBPM: 190
        ).effectiveProfile(referenceYear: 2026)
        #expect(effective.restingHeartRateBPM < effective.maximumHeartRateBPM)
    }

    @Test func testCoefficientProfilesCarryPublishedValues() {
        #expect(AthleteProfile.TRIMPCoefficientProfile.standardMale.multiplier == 0.64)
        #expect(AthleteProfile.TRIMPCoefficientProfile.standardMale.exponent == 1.92)
        #expect(AthleteProfile.TRIMPCoefficientProfile.standardFemale.multiplier == 0.86)
        #expect(AthleteProfile.TRIMPCoefficientProfile.standardFemale.exponent == 1.67)
    }

    // MARK: - Profile store

    @Test func testStoreRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AthleteProfileStore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileAthleteProfileStore(rootURL: directory)

        #expect(store.load() == .missing)
        #expect(store.loadOrDefault() == AthleteProfile())

        let profile = AthleteProfile(
            birthYear: 1990,
            restingHeartRateBPM: 52,
            maximumHeartRateBPM: 195,
            customZoneLowerBoundsBPM: [0, 115, 135, 155, 175],
            trimpCoefficientProfile: .standardFemale
        )
        try store.save(profile)
        #expect(store.load() == .loaded(profile))
        #expect(store.loadOrDefault() == profile)

        // Overwrite wins.
        try store.save(AthleteProfile(restingHeartRateBPM: 58))
        #expect(store.loadOrDefault() == AthleteProfile(restingHeartRateBPM: 58))
    }

    @Test func testCorruptFileFallsBackToDefault() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AthleteProfileStore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileAthleteProfileStore(rootURL: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: directory.appendingPathComponent("athlete-profile.json"))

        #expect(store.load() == .corrupt)
        #expect(store.loadOrDefault() == AthleteProfile())
    }
}
