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

    /// The most elapsed time between two readings of a standalone series that
    /// still counts as measured.
    ///
    /// Such a series holds only the readings that exist, and an Apple Health
    /// one is a single segment, so nothing else shows where they stopped. A
    /// watch reads every few seconds during a run; a minute allows for a few
    /// lost readings.
    static let maximumSeriesGapSeconds = 60.0

    /// Nil when the run has no heart rate or no active time.
    ///
    /// Active time counts between two neighbouring readings of one segment, at
    /// their mean. Where one of the two is missing, across a pause or a
    /// recording gap, or where the readings of a standalone series are more than
    /// `maximumSeriesGapSeconds` apart, there is no reading.
    public init?(workout: RunWorkout, timeline: WorkoutTimeline, zones: HeartRateZones) {
        let activeSeconds = workout.hasRoute ? timeline.totalActiveSeconds : workout.summary.totalActiveSeconds
        guard workout.hasHeartRateData, activeSeconds.isFinite, activeSeconds > 0 else { return nil }
        self.activeSeconds = activeSeconds

        let readsRoutePoints = workout.heartRateSampleSource == .routePoints
        /// The active clock at a reading. A run without a route has no pauses
        /// to leave out.
        func activeClock(at sample: HeartRateSample, index: Int) -> Double {
            if readsRoutePoints { return timeline.activeSeconds(atPointIndex: index) ?? 0 }
            let elapsed = max(0, sample.elapsedSeconds)
            guard workout.hasRoute else { return min(elapsed, activeSeconds) }
            return elapsed >= timeline.totalElapsedSeconds
                ? activeSeconds
                : timeline.elapsedSample(at: elapsed, boundary: .rangeEnd)?.activeSeconds ?? 0
        }

        var index = 0
        var previous: (sample: HeartRateSample, clock: Double)?
        var measuredSeconds = 0.0
        workout.forEachHeartRateSample { sample in
            let clock = activeClock(at: sample, index: index)
            index += 1
            defer { previous = (sample, clock) }
            guard let previous,
                  previous.sample.segmentIndex == sample.segmentIndex,
                  clock > previous.clock,
                  readsRoutePoints
                      || sample.elapsedSeconds - previous.sample.elapsedSeconds <= Self.maximumSeriesGapSeconds,
                  let first = previous.sample.heartRateBPM, MetricValidation.isValidHeartRate(first),
                  let second = sample.heartRateBPM, MetricValidation.isValidHeartRate(second)
            else { return }
            let seconds = clock - previous.clock
            measuredSeconds += seconds
            if let zone = zones.index(for: (first + second) / 2) {
                zoneSeconds[zone] += seconds
            } else {
                belowZone1Seconds += seconds
            }
        }
        withoutReadingSeconds = max(0, activeSeconds - measuredSeconds)
    }
}
