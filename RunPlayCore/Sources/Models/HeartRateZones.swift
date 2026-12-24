import Foundation

/// Five heart-rate zones, given by their lower limits.
///
/// The limits come from the maximum heart rate the user entered. The app never
/// estimates that maximum.
public struct HeartRateZones: Hashable, Sendable {
    public static let count = 5
    public static let defaultLowerPercents = [50, 60, 70, 80, 90]
    /// The maximum heart rates the app accepts, in bpm.
    public static let maximumRange = 100...Int(MetricValidation.validHeartRateRange.upperBound)

    /// Each zone's lowest heart rate in whole bpm, zone 1 first. The limits are
    /// rounded here, so a run is divided at the limits the app shows.
    public let lowerLimits: [Int]

    /// Nil unless the maximum is in `maximumRange` and there are five
    /// percentages that rise from zone to zone, up to 100.
    public init?(maximumBPM: Int, lowerPercents: [Int] = Self.defaultLowerPercents) {
        guard Self.maximumRange.contains(maximumBPM), Self.areValid(lowerPercents: lowerPercents) else {
            return nil
        }
        lowerLimits = lowerPercents.map { Self.beatsPerMinute(percent: $0, ofMaximum: maximumBPM) }
    }

    public static func areValid(lowerPercents: [Int]) -> Bool {
        lowerPercents.count == count
            && lowerPercents.allSatisfy { (1...100).contains($0) }
            && zip(lowerPercents, lowerPercents.dropFirst()).allSatisfy { $0 < $1 }
    }

    public static func beatsPerMinute(percent: Int, ofMaximum maximumBPM: Int) -> Int {
        Int((Double(maximumBPM * percent) / 100).rounded())
    }

    /// The zone index, 0 for zone 1, or nil below zone 1. A heart rate on a
    /// limit is in the zone that starts there. Zone 5 has no upper limit.
    func index(for heartRateBPM: Double) -> Int? {
        lowerLimits.lastIndex { Double($0) <= heartRateBPM }
    }
}

/// How a run's active time divides over the heart-rate zones.
///
/// Derived when a run is opened and never stored. The parts add up to
/// `activeSeconds`.
public struct HeartRateZoneTimes: Hashable, Sendable {
    /// Active time in each zone, zone 1 first.
    public private(set) var zoneSeconds = [Double](repeating: 0, count: HeartRateZones.count)
    public private(set) var belowZone1Seconds = 0.0
    public private(set) var withoutReadingSeconds = 0.0
    public let activeSeconds: Double

    /// Nil when the run has no heart rate or no active time.
    ///
    /// Active time counts by the rule in `TimeWeightedMean`: between two
    /// neighbouring valid readings of one segment, at their mean, when they are
    /// at most `TimeWeightedMean.maximumSeriesGapSeconds` apart. The rest of the
    /// active time is without a reading: before the first valid reading of a
    /// segment, after the last one, and in longer gaps.
    public init?(workout: RunWorkout, timeline: WorkoutTimeline, zones: HeartRateZones) {
        let activeSeconds = workout.hasRoute ? timeline.totalActiveSeconds : workout.summary.totalActiveSeconds
        guard workout.hasHeartRateData, activeSeconds.isFinite, activeSeconds > 0 else { return nil }
        self.activeSeconds = activeSeconds

        var measuredSeconds = 0.0
        timeline.averageHeartRate(of: workout) { interval in
            measuredSeconds += interval.seconds
            if let zone = zones.index(for: interval.mean) {
                zoneSeconds[zone] += interval.seconds
            } else {
                belowZone1Seconds += interval.seconds
            }
        }
        withoutReadingSeconds = max(0, activeSeconds - measuredSeconds)
    }
}
