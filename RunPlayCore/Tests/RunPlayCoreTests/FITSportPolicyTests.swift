import Foundation
import Testing
@testable import RunPlayCore

/// Sport and sub-sport raw values are the FIT profile `sport` and `sub_sport`
/// enums, as Garmin's C++, C, and Swift SDKs define them (`FIT_SPORT_*`,
/// `Sport`; `FIT_SUB_SPORT_*`, `SubSport`). The comment on each value is its
/// profile name.
@Suite struct FITSportPolicyTests {

    /// Only `running` and `wheelchair_push_run` import as runs; every other
    /// sport of Garmin's profile is unsupported. A value outside the profile,
    /// `invalid` (0xFF) included, is an unrecognised sport treated as running.
    @Test func testOnlyRunningSportsImportAndUnknownValuesAreTreatedAsRunning() {
        for rawValue in UInt8.min...UInt8.max {
            if let sport = FITSport(rawValue: rawValue), sport != .invalid {
                #expect(
                    FITSportPolicy.classify(sport: rawValue) == ((rawValue == 1 || rawValue == 66) ? .running : .unsupported),
                    "sport \(rawValue)"
                )
            } else {
                #expect(
                    FITSportPolicy.classify(sport: rawValue) == .unknownTreatedAsRunning,
                    "sport \(rawValue)"
                )
                #expect(
                    FITSportPolicy.displayName(sport: rawValue) == "Unrecognised",
                    "sport \(rawValue)"
                )
            }
        }
    }

    /// The two wheelchair sports: a push walk is not a run, a push run is.
    private static let sportRows: [(rawValue: UInt8, name: String, classification: FITSessionSportClassification)] = [
            (65, "Wheelchair push walk", .unsupported),  // wheelchair_push_walk
            (66, "Wheelchair push run", .running),       // wheelchair_push_run
        ]

    @Test(arguments: FITSportPolicyTests.sportRows)
    func testSportsAddedFromTheProfileHaveNamesAndClassifications(
        rawValue: UInt8, name: String, classification: FITSessionSportClassification
    ) {
            #expect(
                FITSportPolicy.classify(sport: rawValue) == classification,
                "sport \(rawValue)"
            )
            #expect(FITSportPolicy.displayName(sport: rawValue) == name, "sport \(rawValue)")
    }

    /// A push run imports as a run, so its workout's activity type is
    /// `running`, the same value an unrecognised sport gets.
    @Test func testWheelchairPushRunIsStoredAsARun() {
        #expect(FITSportPolicy.activityType(sport: 66) == "running")  // wheelchair_push_run
    }

    private static let subSportRows: [(rawValue: UInt8, name: String)] = [
            (1, "Treadmill"),        // treadmill
            (2, "Street"),           // street
            (3, "Trail"),            // trail
            (4, "Track"),            // track
            (45, "Indoor"),          // indoor_running
            (58, "Virtual"),         // virtual_activity
            (59, "Obstacle race"),   // obstacle
            (67, "Ultra"),           // ultra
            (82, "Adventure race"),  // adventure_race
            (87, "Indoor"),          // indoor_wheelchair_run
        ]

    @Test(arguments: FITSportPolicyTests.subSportRows)
    func testRunningSubSportsUseTheirProfileNames(rawValue: UInt8, name: String) {
            #expect(
                FITSportPolicy.subSportDescription(subSport: rawValue) == name,
                "sub_sport \(rawValue)"
            )
    }

    /// One row for each way a sub-sport stays hidden. A value the profile
    /// assigns to a sport that does not import as a run takes the same
    /// branch as a value outside the profile. 86 has no sport comment, but
    /// its name pairs it with `wheelchair_push_walk` (65), which is
    /// unsupported, as walking is; it is also the neighbour of 87 ("Indoor").
    @Test func testMissingGenericInvalidAndOtherSubSportsStayHidden() {
        #expect(FITSportPolicy.subSportDescription(subSport: nil) == nil)   // absent
        #expect(FITSportPolicy.subSportDescription(subSport: 0) == nil)     // generic
        #expect(FITSportPolicy.subSportDescription(subSport: 0xFF) == nil)  // invalid
        #expect(FITSportPolicy.subSportDescription(subSport: 86) == nil)    // indoor_wheelchair_walk: no named case
    }
}
