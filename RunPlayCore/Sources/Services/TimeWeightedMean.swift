import Foundation

/// The mean of a run's readings, weighted by time.
///
/// Each interval between two neighbouring valid readings of one route segment
/// counts at their mean, weighted by its active time, when the two are at most
/// `maximumSeriesGapSeconds` of elapsed time apart. A missing reading between
/// them does not end the interval: many devices record heart rate less often
/// than position. A stretch with a reading every second counts no more than an
/// equally long one with a reading every ten seconds. Without such an interval,
/// as with one reading alone, the result is the plain mean of the valid
/// readings.
///
/// Every average of heart rate, power, cadence and running dynamics uses this
/// type, and so does the time in each heart-rate zone.
struct TimeWeightedMean: Sendable {
    /// The most elapsed time between two valid readings that still counts as
    /// measured.
    ///
    /// Not every source marks where its readings stop: an Apple Health series
    /// is a single segment that holds only the readings that exist. A watch
    /// reads every few seconds during a run; a minute allows for a few lost
    /// readings.
    static let maximumSeriesGapSeconds = 60.0

    struct Totals: Sendable {
        fileprivate(set) var weightedSum = 0.0
        fileprivate(set) var seconds = 0.0
        fileprivate(set) var sum = 0.0
        fileprivate(set) var count = 0

        var mean: Double? {
            if seconds > 0 { return weightedSum / seconds }
            return count > 0 ? sum / Double(count) : nil
        }
    }

    private(set) var totals = Totals()
    /// The last valid reading.
    private var previous: (reading: Double, clock: Double, elapsed: Double, segment: Int)?

    var mean: Double? { totals.mean }

    /// Adds the next reading, in time order.
    ///
    /// - Parameters:
    ///   - reading: The valid reading, or nil where there is none, which
    ///     changes nothing.
    ///   - clock: The active clock, which gives an interval its weight.
    ///   - elapsed: The elapsed clock, which the gap limit applies to.
    /// - Returns: The interval this reading closes, when it counts.
    @discardableResult
    mutating func add(
        _ reading: Double?,
        clock: Double,
        elapsed: Double,
        segment: Int
    ) -> (mean: Double, seconds: Double)? {
        guard let reading else { return nil }
        totals.sum += reading
        totals.count += 1
        defer { previous = (reading, clock, elapsed, segment) }
        guard let previous,
              previous.segment == segment,
              clock > previous.clock,
              elapsed - previous.elapsed <= Self.maximumSeriesGapSeconds
        else { return nil }
        let interval = (mean: (previous.reading + reading) / 2, seconds: clock - previous.clock)
        totals.weightedSum += interval.mean * interval.seconds
        totals.seconds += interval.seconds
        return interval
    }
}

/// Time-weighted means over any range of readings, each in constant time.
struct TimeWeightedMeanIndex: Sendable {
    private var running = TimeWeightedMean()
    /// How many of the first `n` readings are valid, at index `n`.
    private var validCounts = [0]
    /// The totals after the first `n` valid readings, at index `n`.
    private var totals = [TimeWeightedMean.Totals()]

    init(capacity: Int) {
        validCounts.reserveCapacity(capacity + 1)
    }

    mutating func append(_ reading: Double?, clock: Double, elapsed: Double, segment: Int) {
        if reading != nil {
            running.add(reading, clock: clock, elapsed: elapsed, segment: segment)
            totals.append(running.totals)
        }
        validCounts.append(totals.count - 1)
    }

    /// The mean of the readings in `range`, which must lie in the readings
    /// added. An interval counts when both of its readings are in the range.
    func mean(in range: Range<Int>) -> Double? {
        let validBefore = validCounts[range.lowerBound]
        let validThrough = validCounts[range.upperBound]
        guard validThrough > validBefore else { return nil }
        let start = totals[validBefore]
        let end = totals[validThrough]
        // The range's first valid reading, wherever it is, closes an interval
        // that began before the range.
        let firstReading = totals[validBefore + 1]
        var result = TimeWeightedMean.Totals()
        result.weightedSum = end.weightedSum - firstReading.weightedSum
        result.seconds = end.seconds - firstReading.seconds
        result.sum = end.sum - start.sum
        result.count = end.count - start.count
        return result.mean
    }
}
