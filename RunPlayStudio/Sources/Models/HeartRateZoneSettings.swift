import Foundation
import RunPlayCore

/// The maximum heart rate and the zone limits from the Heart Rate settings.
///
/// Views read it with `@AppStorage`, so a change in Settings shows at once.
struct HeartRateZoneSettings: Equatable {
    static let defaultsKey = "heartRateZones"

    /// The user's maximum heart rate in bpm. Nil until the user enters one: the
    /// app never estimates it.
    var maximumBPM: Int?
    /// Where each zone starts, in percent of the maximum, zone 1 first.
    var lowerPercents = HeartRateZones.defaultLowerPercents

    /// Nil until a maximum is set.
    var zones: HeartRateZones? {
        maximumBPM.flatMap { HeartRateZones(maximumBPM: $0, lowerPercents: lowerPercents) }
    }

    /// The percentages a zone can start at without crossing its neighbours.
    func allowedPercents(forZoneAt index: Int) -> ClosedRange<Int> {
        let lowest = index > 0 ? lowerPercents[index - 1] + 1 : 1
        let highest = index + 1 < lowerPercents.count ? lowerPercents[index + 1] - 1 : 100
        return lowest...max(lowest, highest)
    }
}

extension HeartRateZoneSettings: RawRepresentable {
    /// Coded instead of the settings: a `RawRepresentable` type codes itself
    /// through `rawValue`, which would never end here.
    private struct Stored: Codable {
        var maximumBPM: Int?
        var lowerPercents: [Int]
    }

    /// Unusable stored text reads as nil, and `@AppStorage` then uses the
    /// defaults.
    init?(rawValue: String) {
        guard let stored = try? JSONDecoder().decode(Stored.self, from: Data(rawValue.utf8)),
              HeartRateZones.areValid(lowerPercents: stored.lowerPercents),
              stored.maximumBPM.map(HeartRateZones.maximumRange.contains) ?? true
        else { return nil }
        self.init(maximumBPM: stored.maximumBPM, lowerPercents: stored.lowerPercents)
    }

    var rawValue: String {
        let stored = Stored(maximumBPM: maximumBPM, lowerPercents: lowerPercents)
        let encoder = JSONEncoder()
        // Equal settings need equal text: `==` compares raw values.
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(stored)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// The panes of the Settings window.
enum SettingsPane: String {
    case elevation
    case heartRate

    static let defaultsKey = "settingsPane"
}
