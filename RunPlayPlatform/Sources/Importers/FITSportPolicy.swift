import Foundation
import RunPlayCore

/// How one FIT session's sport maps onto RunPlay Studio's running-only product.
public enum FITSessionSportClassification: String, Codable, Hashable, Sendable, CaseIterable {
    /// FIT profile `running` or `wheelchair_push_run`.
    case running
    /// Sport field missing, or a raw value outside the known profile enum.
    /// Treated as running, but the session carries an explicit warning.
    case unknownTreatedAsRunning
    /// A known profile sport that this product does not analyse.
    case unsupported

    public var isImportable: Bool {
        switch self {
        case .running, .unknownTreatedAsRunning: return true
        case .unsupported: return false
        }
    }
}

/// Single source of truth for FIT sport handling.
///
/// The scanner and the importer both call this. Duplicating the policy is what
/// previously allowed a session to be listed as importable in one place and
/// rejected in another.
///
/// Policy: `FITSport.running` and `FITSport.wheelchairPushRun` are supported,
/// and a push run imports as a run; a missing or unrecognised sport falls back
/// to running with a warning; every other known profile sport — **including
/// walking, hiking, and wheelchair push walk** — is unsupported. This
/// deliberately differs from `StravaActivityTypePolicy`, whose walk/hike
/// acceptance applies to Strava bulk-export metadata rows rather than to FIT
/// session messages.
enum FITSportPolicy {

    public static func classify(sport rawSport: UInt8?) -> FITSessionSportClassification {
        guard let rawSport else { return .unknownTreatedAsRunning }
        guard let sport = FITSport(rawValue: rawSport), sport != .invalid else { return .unknownTreatedAsRunning }
        return sport.isRunning ? .running : .unsupported
    }

    public static func classify(session: FITSessionMessage) -> FITSessionSportClassification {
        classify(sport: session.sport)
    }

    /// Human-readable sport name for the review sheet. Never exposes raw
    /// numeric profile internals for values the profile enum recognises.
    public static func displayName(sport rawSport: UInt8?) -> String {
        guard let rawSport else { return platformLocalized("Unspecified") }
        guard let sport = FITSport(rawValue: rawSport), sport != .invalid else { return platformLocalized("Unrecognised") }
        return displayName(sport)
    }

    /// Sub-sport is surfaced only for profile values that are meaningful for a
    /// run; the full sub-sport enum is not modelled, so every other value
    /// stays hidden rather than leaking a bare number into the UI. Raw values
    /// are the FIT profile `sub_sport` enum (`FIT_SUB_SPORT_*` in Garmin's
    /// SDKs), named in the comment on each case.
    public static func subSportDescription(subSport rawSubSport: UInt8?) -> String? {
        guard let rawSubSport, rawSubSport != FITParser.invalidUint8, rawSubSport != 0 else {
            return nil
        }
        switch rawSubSport {
        case 1: return platformLocalized("Treadmill")        // treadmill
        case 2: return platformLocalized("Street")           // street
        case 3: return platformLocalized("Trail")            // trail
        case 4: return platformLocalized("Track")            // track
        case 45: return platformLocalized("Indoor")          // indoor_running
        case 58: return platformLocalized("Virtual")         // virtual_activity
        case 59: return platformLocalized("Obstacle race")   // obstacle
        case 67: return platformLocalized("Ultra")           // ultra
        case 82: return platformLocalized("Adventure race")  // adventure_race
        case 87: return platformLocalized("Indoor")          // indoor_wheelchair_run
        default: return nil
        }
    }

    /// Activity type string stored on `WorkoutMetadata`.
    public static func activityType(sport rawSport: UInt8?) -> String {
        guard let rawSport, let sport = FITSport(rawValue: rawSport), sport != .invalid else { return "running" }
        switch sport {
        case .running, .wheelchairPushRun: return "running"
        case .walking: return "walking"
        case .hiking: return "hiking"
        case .cycling: return "cycling"
        case .swimming: return "swimming"
        case .generic, .training: return "running"
        default: return "running"
        }
    }

    private static func displayName(_ sport: FITSport) -> String {
        // #lizard forgives(cyclomatic_complexity): an exhaustive mapping from
        // each FIT sport to its localized display name.
        switch sport {
        case .running: return platformLocalized("Running")
        case .cycling: return platformLocalized("Cycling")
        case .swimming: return platformLocalized("Swimming")
        case .walking: return platformLocalized("Walking")
        case .hiking: return platformLocalized("Hiking")
        case .generic: return platformLocalized("Generic")
        case .training: return platformLocalized("Training")
        case .transition: return platformLocalized("Transition")
        case .multisport: return platformLocalized("Multisport")
        case .rowing: return platformLocalized("Rowing")
        case .fitnessEquipment: return platformLocalized("Fitness equipment")
        case .crossCountrySkiing: return platformLocalized("Cross-country skiing")
        case .alpineSkiing: return platformLocalized("Alpine skiing")
        case .snowboarding: return platformLocalized("Snowboarding")
        case .paddling: return platformLocalized("Paddling")
        case .inlineSkating: return platformLocalized("Inline skating")
        case .rockClimbing: return platformLocalized("Rock climbing")
        case .hiit: return platformLocalized("HIIT")
        case .basketball: return platformLocalized("Basketball")
        case .soccer: return platformLocalized("Soccer")
        case .tennis: return platformLocalized("Tennis")
        case .americanFootball: return platformLocalized("American football")
        case .mountaineering: return platformLocalized("Mountaineering")
        case .flying: return platformLocalized("Flying")
        case .eBiking: return platformLocalized("E-biking")
        case .motorcycling: return platformLocalized("Motorcycling")
        case .boating: return platformLocalized("Boating")
        case .driving: return platformLocalized("Driving")
        case .golf: return platformLocalized("Golf")
        case .hangGliding: return platformLocalized("Hang gliding")
        case .horsebackRiding: return platformLocalized("Horseback riding")
        case .hunting: return platformLocalized("Hunting")
        case .fishing: return platformLocalized("Fishing")
        case .sailing: return platformLocalized("Sailing")
        case .iceSkating: return platformLocalized("Ice skating")
        case .skyDiving: return platformLocalized("Skydiving")
        case .snowshoeing: return platformLocalized("Snowshoeing")
        case .snowmobiling: return platformLocalized("Snowmobiling")
        case .standUpPaddleboarding: return platformLocalized("Stand-up paddleboarding")
        case .surfing: return platformLocalized("Surfing")
        case .wakeboarding: return platformLocalized("Wakeboarding")
        case .waterSkiing: return platformLocalized("Water skiing")
        case .kayaking: return platformLocalized("Kayaking")
        case .rafting: return platformLocalized("Rafting")
        case .windsurfing: return platformLocalized("Windsurfing")
        case .kitesurfing: return platformLocalized("Kitesurfing")
        case .tactical: return platformLocalized("Tactical")
        case .jumpmaster: return platformLocalized("Jumpmaster")
        case .boxing: return platformLocalized("Boxing")
        case .floorClimbing: return platformLocalized("Floor climbing")
        case .baseball: return platformLocalized("Baseball")
        case .diving: return platformLocalized("Diving")
        case .shooting: return platformLocalized("Sport shooting")
        case .winterSport: return platformLocalized("Winter sports")
        case .grinding: return platformLocalized("Sail grinding")
        case .videoGaming: return platformLocalized("Video gaming")
        case .racket: return platformLocalized("Racket sports")
        case .wheelchairPushWalk: return platformLocalized("Wheelchair push walk")
        case .wheelchairPushRun: return platformLocalized("Wheelchair push run")
        case .meditation: return platformLocalized("Meditation")
        case .paraSport: return platformLocalized("Para sports")
        case .discGolf: return platformLocalized("Disc golf")
        case .teamSport: return platformLocalized("Team sports")
        case .cricket: return platformLocalized("Cricket")
        case .rugby: return platformLocalized("Rugby")
        case .hockey: return platformLocalized("Hockey")
        case .lacrosse: return platformLocalized("Lacrosse")
        case .volleyball: return platformLocalized("Volleyball")
        case .waterTubing: return platformLocalized("Water tubing")
        case .wakesurfing: return platformLocalized("Wakesurfing")
        case .waterSport: return platformLocalized("Water sports")
        case .archery: return platformLocalized("Archery")
        case .mixedMartialArts: return platformLocalized("Mixed martial arts")
        case .motorSports: return platformLocalized("Motor sports")
        case .snorkeling: return platformLocalized("Snorkeling")
        case .dance: return platformLocalized("Dance")
        case .jumpRope: return platformLocalized("Jump rope")
        case .poolApnea: return platformLocalized("Pool apnea")
        case .mobility: return platformLocalized("Mobility")
        case .geocaching: return platformLocalized("Geocaching")
        case .canoeing: return platformLocalized("Canoeing")
        case .all: return platformLocalized("All sports")
        case .invalid: return platformLocalized("Unrecognised")
        }
    }
}
