package enum EngineElevationProfile {
    package static func build(
        samples: Span<EngineElevationProfileInput>, policy: EngineElevationProfilePolicy
    ) throws(ElevationProfileError) -> EngineElevationProfileResult {
        let count = samples.count
        if count == 0 {
            return .init(samples: [], rejectedAltitudeCount: 0, runCount: 0, reliableRunCount: 0,
                         hasMeaningfulElevation: false, totalAscentMeters: 0, totalDescentMeters: 0)
        }
        guard count <= EngineRouteLimits.maxRouteInputSamples else { throw .resourceLimit }
        try validate(policy)
        try validate(samples)

        var output = unsafe [EngineElevationProfileSample](unsafeUninitializedCapacity: count) { buffer, initialized in
            // SAFETY: each element is initialized once, in bounds, before any stage reads or mutates it.
            for index in samples.indices {
                let sample = samples[index]
                var value = EngineElevationProfileSample()
                if sample.hasAltitude != 0 {
                    let altitude = sample.altitudeMeters
                    if altitude.isFinite && altitude >= policy.plausibleAltitudeMinimumMeters
                        && altitude <= policy.plausibleAltitudeMaximumMeters {
                        value.setWorkingAltitude(altitude)
                    } else {
                        value.rejectAltitude()
                    }
                }
                unsafe buffer.initializeElement(at: index, to: value)
                initialized += 1
            }
        }
        var runCount = 0
        var reliableRunCount = 0
        do {
            // The stages mutate one fixed-size buffer, so a MutableSpan avoids per-access array uniqueness checks.
            var working = output.mutableSpan
            rejectEndpoints(samples, policy, &working)
            rejectInterior(samples, policy, &working)
            rejectExcursions(samples, policy, &working)
            fillRejected(samples, &working)
            (runCount, reliableRunCount) = smoothRuns(samples, policy, &working)
            cumulativeGainLoss(policy, &working)
        }

        var rejectedCount = 0
        for sample in output where sample.sourceAltitudeWasRejected {
            rejectedCount += 1
        }
        let last = output[count - 1]
        let meaningful = last.reliableIntervalCount > 0
        return .init(samples: output, rejectedAltitudeCount: rejectedCount,
                     runCount: runCount, reliableRunCount: reliableRunCount,
                     hasMeaningfulElevation: meaningful,
                     totalAscentMeters: meaningful ? last.cumulativeAscentMeters : 0,
                     totalDescentMeters: meaningful ? last.cumulativeDescentMeters : 0)
    }

    private static func validate(_ policy: EngineElevationProfilePolicy) throws(ElevationProfileError) {
        guard hasFiniteDistances(policy), hasDistancesAndCountsInRange(policy) else { throw .invalidPolicy }
    }

    private static func hasFiniteDistances(_ policy: EngineElevationProfilePolicy) -> Bool {
        guard policy.plausibleAltitudeMinimumMeters.isFinite,
              policy.plausibleAltitudeMaximumMeters.isFinite,
              policy.spikeMinimumDeviationMeters.isFinite,
              policy.shortExcursionMinimumDeviationMeters.isFinite,
              policy.spikeMaximumNeighborDifferenceMeters.isFinite,
              policy.spikeMaximumHorizontalSpanMeters.isFinite,
              policy.smoothingRadiusMeters.isFinite,
              policy.gainLossDeadbandMeters.isFinite else { return false }
        return true
    }

    private static func hasDistancesAndCountsInRange(_ policy: EngineElevationProfilePolicy) -> Bool {
        guard policy.plausibleAltitudeMinimumMeters <= policy.plausibleAltitudeMaximumMeters,
              policy.spikeMinimumDeviationMeters >= 0,
              policy.shortExcursionMinimumDeviationMeters >= policy.spikeMinimumDeviationMeters,
              policy.shortExcursionMaximumSampleCount >= 1,
              policy.spikeMaximumNeighborDifferenceMeters >= 0,
              policy.spikeMaximumHorizontalSpanMeters >= 0,
              policy.smoothingRadiusMeters >= 0,
              policy.minimumReliableSampleCount >= 2,
              policy.gainLossDeadbandMeters >= 0 else { return false }
        return true
    }

    private static func validate(_ samples: Span<EngineElevationProfileInput>) throws(ElevationProfileError) {
        guard samples[0].continuityGroup == 0 else { throw .invalidInputContract }
        var previousGroup: Int32 = 0
        for index in samples.indices {
            let sample = samples[index]
            guard sample.hasAltitude <= 1, sample.continuityGroup >= previousGroup,
                  sample.continuityGroup - previousGroup <= 1 else { throw .invalidInputContract }
            previousGroup = sample.continuityGroup
        }
    }

    private static func interpolate(_ first: Double, _ second: Double, _ fraction: Double) -> Double {
        let difference = second - first
        let scaled = difference * fraction
        return first + scaled
    }

    private static func clampUnit(_ fraction: Double) -> Double {
        if fraction < 0 { return 0 }
        if fraction > 1 { return 1 }
        return fraction
    }

    private static func positivePart(_ value: Double) -> Double {
        // C++ std::max(0.0, value) keeps its first argument for NaN and signed zero.
        value > 0 ? value : 0
    }
}

extension EngineElevationProfileSample {
    fileprivate mutating func setWorkingAltitude(_ altitude: Double) {
        correctedAltitudeMeters = altitude
        hasCorrectedAltitude = true
    }

    fileprivate mutating func rejectAltitude() {
        correctedAltitudeMeters = 0
        hasCorrectedAltitude = false
        sourceAltitudeWasRejected = true
    }
}

extension EngineElevationProfile {
    private static func rejectEndpoints(
        _ samples: Span<EngineElevationProfileInput>, _ policy: EngineElevationProfilePolicy,
        _ output: inout MutableSpan<EngineElevationProfileSample>
    ) {
        let count = samples.count
        guard count >= 3 else { return }
        var cursor = 0
        while cursor < count {
            guard output[cursor].hasCorrectedAltitude else {
                cursor += 1
                continue
            }
            let group = samples[cursor].continuityGroup
            let start = cursor
            cursor += 1
            while cursor < count && samples[cursor].continuityGroup == group
                && output[cursor].hasCorrectedAltitude {
                cursor += 1
            }
            let end = cursor
            if end - start < 3 { continue }

            // Both decisions must read the same, pre-mutation working altitudes.
            let rejectLeading = isEndpointSpike(start, near: start + 1, far: start + 2,
                                                samples: samples, policy: policy, output: output)
            let rejectTrailing = isEndpointSpike(end - 1, near: end - 2, far: end - 3,
                                                 samples: samples, policy: policy, output: output)
            if rejectLeading { output[start].rejectAltitude() }
            if rejectTrailing { output[end - 1].rejectAltitude() }
        }
    }

    private static func isEndpointSpike(
        _ index: Int, near nearIndex: Int, far farIndex: Int,
        samples: Span<EngineElevationProfileInput>, policy: EngineElevationProfilePolicy,
        output: borrowing MutableSpan<EngineElevationProfileSample>
    ) -> Bool {
        guard output[index].hasCorrectedAltitude, output[nearIndex].hasCorrectedAltitude,
              output[farIndex].hasCorrectedAltitude else { return false }
        let endpoint = output[index].correctedAltitudeMeters
        let near = output[nearIndex].correctedAltitudeMeters
        let far = output[farIndex].correctedAltitudeMeters
        if abs(near - far) > policy.spikeMaximumNeighborDifferenceMeters { return false }

        let travelledSpan = abs(samples[farIndex].distanceMeters - samples[index].distanceMeters)
        let midpoint = (near + far) / 2
        if !travelledSpan.isFinite || travelledSpan > policy.spikeMaximumHorizontalSpanMeters
            || abs(endpoint - midpoint) < policy.spikeMinimumDeviationMeters
            || abs(endpoint - near) < policy.spikeMinimumDeviationMeters
            || abs(endpoint - far) < policy.spikeMinimumDeviationMeters {
            return false
        }
        return true
    }

    private static func rejectInterior(
        _ samples: Span<EngineElevationProfileInput>, _ policy: EngineElevationProfilePolicy,
        _ output: inout MutableSpan<EngineElevationProfileSample>
    ) {
        let count = samples.count
        guard count >= 3 else { return }
        for index in 1..<(count - 1) {
            guard samples[index - 1].continuityGroup == samples[index].continuityGroup,
                  samples[index].continuityGroup == samples[index + 1].continuityGroup,
                  output[index - 1].hasCorrectedAltitude, output[index].hasCorrectedAltitude,
                  output[index + 1].hasCorrectedAltitude else { continue }
            let previous = output[index - 1].correctedAltitudeMeters
            let current = output[index].correctedAltitudeMeters
            let next = output[index + 1].correctedAltitudeMeters
            if abs(previous - next) > policy.spikeMaximumNeighborDifferenceMeters { continue }
            let horizontalSpan = samples[index + 1].distanceMeters - samples[index - 1].distanceMeters
            if !horizontalSpan.isFinite || horizontalSpan > policy.spikeMaximumHorizontalSpanMeters { continue }

            let midpoint = (previous + next) / 2
            if abs(current - midpoint) < policy.spikeMinimumDeviationMeters
                || abs(current - previous) < policy.spikeMinimumDeviationMeters
                || abs(current - next) < policy.spikeMinimumDeviationMeters { continue }
            output[index].rejectAltitude()
        }
    }

    private static func rejectExcursions(
        _ samples: Span<EngineElevationProfileInput>, _ policy: EngineElevationProfilePolicy,
        _ output: inout MutableSpan<EngineElevationProfileSample>
    ) {
        let count = samples.count
        let maxExcursion = policy.shortExcursionMaximumSampleCount
        guard count >= 4, maxExcursion >= 2 else { return }
        var start = 1
        while start + 1 < count {
            guard output[start].hasCorrectedAltitude else {
                start += 1
                continue
            }

            let first = output[start].correctedAltitudeMeters
            let end = excursionEnd(from: start, first: first, samples: samples, policy: policy, output: output)

            guard end - start >= 2, end < count,
                  samples[start - 1].continuityGroup == samples[start].continuityGroup,
                  samples[end].continuityGroup == samples[start].continuityGroup,
                  output[start - 1].hasCorrectedAltitude, output[end].hasCorrectedAltitude else {
                start += 1
                continue
            }
            let before = output[start - 1].correctedAltitudeMeters
            let after = output[end].correctedAltitudeMeters
            if abs(before - after) > policy.spikeMaximumNeighborDifferenceMeters {
                start += 1
                continue
            }

            let midpoint = (before + after) / 2
            if !isShortExtremeExcursion(start, end, midpoint: midpoint, samples: samples, policy: policy, output: output) {
                start += 1
                continue
            }
            for index in start..<end {
                output[index].rejectAltitude()
            }
            start = end
        }
    }

    /// The end of the candidate excursion that starts at `start`: the run grows
    /// while it is shorter than the longest excursion, stays in the continuity
    /// group of `start`, has corrected altitudes, and stays within the neighbour
    /// difference of `first`, the altitude at `start`.
    private static func excursionEnd(
        from start: Int, first: Double, samples: Span<EngineElevationProfileInput>,
        policy: EngineElevationProfilePolicy, output: borrowing MutableSpan<EngineElevationProfileSample>
    ) -> Int {
        let count = samples.count
        let maxExcursion = policy.shortExcursionMaximumSampleCount
        var end = start + 1
        while end + 1 < count && UInt64(end - start) < maxExcursion
            && samples[end].continuityGroup == samples[start].continuityGroup
            && output[end].hasCorrectedAltitude
            && abs(output[end].correctedAltitudeMeters - first) <= policy.spikeMaximumNeighborDifferenceMeters {
            end += 1
        }
        return end
    }

    /// Whether every sample of `start..<end` has a corrected altitude at least
    /// the excursion deviation away from `midpoint`, and the excursion with its
    /// two neighbours spans no more than the spike horizontal span.
    private static func isShortExtremeExcursion(
        _ start: Int, _ end: Int, midpoint: Double, samples: Span<EngineElevationProfileInput>,
        policy: EngineElevationProfilePolicy, output: borrowing MutableSpan<EngineElevationProfileSample>
    ) -> Bool {
        var extreme = true
        for index in start..<end {
            if !output[index].hasCorrectedAltitude
                || abs(output[index].correctedAltitudeMeters - midpoint) < policy.shortExcursionMinimumDeviationMeters {
                extreme = false
                break
            }
        }

        let horizontalSpan = samples[end].distanceMeters - samples[start - 1].distanceMeters
        if !extreme || !horizontalSpan.isFinite || horizontalSpan > policy.spikeMaximumHorizontalSpanMeters {
            return false
        }
        return true
    }
}

extension EngineElevationProfile {
    private static func fillRejected(
        _ samples: Span<EngineElevationProfileInput>, _ output: inout MutableSpan<EngineElevationProfileSample>
    ) {
        let count = samples.count
        guard count >= 3 else { return }
        for index in 0..<count {
            output[index].cumulativeSignedChangeMeters = 0
            output[index].reliableIntervalCount = 0
        }

        // Stage interpolation in spare output fields so fills don't chain.
        for index in 1..<(count - 1) {
            guard output[index].sourceAltitudeWasRejected,
                  samples[index - 1].continuityGroup == samples[index].continuityGroup,
                  samples[index].continuityGroup == samples[index + 1].continuityGroup,
                  output[index - 1].hasCorrectedAltitude,
                  output[index + 1].hasCorrectedAltitude else { continue }
            let previous = output[index - 1].correctedAltitudeMeters
            let next = output[index + 1].correctedAltitudeMeters
            let span = samples[index + 1].distanceMeters - samples[index - 1].distanceMeters
            let fraction = span > 0 ? (samples[index].distanceMeters - samples[index - 1].distanceMeters) / span : 0.5
            output[index].cumulativeSignedChangeMeters = interpolate(previous, next, clampUnit(fraction))
            output[index].reliableIntervalCount = 1
        }

        for index in 1..<(count - 1) where output[index].reliableIntervalCount != 0 {
            let fill = output[index].cumulativeSignedChangeMeters
            output[index].setWorkingAltitude(fill)
            output[index].cumulativeSignedChangeMeters = 0
            output[index].reliableIntervalCount = 0
        }
    }

    private static func smoothRuns(
        _ samples: Span<EngineElevationProfileInput>, _ policy: EngineElevationProfilePolicy,
        _ output: inout MutableSpan<EngineElevationProfileSample>
    ) -> (Int, Int) {
        let count = samples.count
        var cursor = 0
        var nextRunID: Int32 = 0
        var runCount = 0
        var reliableRunCount = 0
        while cursor < count {
            guard output[cursor].hasCorrectedAltitude else {
                output[cursor].runIdentifier = -1
                output[cursor].reliableRunIdentifier = -1
                cursor += 1
                continue
            }

            let segment = samples[cursor].continuityGroup
            let start = cursor
            cursor += 1
            while cursor < count && samples[cursor].continuityGroup == segment
                && output[cursor].hasCorrectedAltitude {
                cursor += 1
            }
            let end = cursor
            let runID = nextRunID
            nextRunID += 1
            runCount += 1
            let reliable = UInt64(end - start) >= policy.minimumReliableSampleCount
            if reliable { reliableRunCount += 1 }
            for index in start..<end {
                output[index].runIdentifier = runID
                output[index].reliableRunIdentifier = reliable ? runID : -1
            }
            if !reliable || policy.smoothingRadiusMeters == 0 { continue }
            smoothRun(start: start, end: end, samples: samples, radius: policy.smoothingRadiusMeters, output: &output)
        }
        return (runCount, reliableRunCount)
    }

    private static func smoothRun(
        start: Int, end: Int, samples: Span<EngineElevationProfileInput>, radius: Double,
        output: inout MutableSpan<EngineElevationProfileSample>
    ) {
        // The output descent field is temporary storage of the unsmoothed values.
        for index in start..<end {
            let unsmoothed = output[index].correctedAltitudeMeters
            output[index].cumulativeDescentMeters = unsmoothed
        }

        var left = start
        var right = start
        var sum = 0.0
        var windowCount = 0
        for index in start..<end {
            let center = samples[index].distanceMeters
            let upper = center + radius
            while right < end && samples[right].distanceMeters <= upper {
                sum += output[right].cumulativeDescentMeters
                windowCount += 1
                right += 1
            }
            let lower = center - radius
            while left < right {
                guard samples[left].distanceMeters < lower else { break }
                sum -= output[left].cumulativeDescentMeters
                windowCount -= 1
                left += 1
            }
            let smoothed = windowCount > 0 ? sum / Double(windowCount) : output[index].cumulativeDescentMeters
            output[index].setWorkingAltitude(smoothed)
        }

        // Do not move endpoints of a recorded span.
        let first = output[start].cumulativeDescentMeters
        let last = output[end - 1].cumulativeDescentMeters
        output[start].setWorkingAltitude(first)
        output[end - 1].setWorkingAltitude(last)
        for index in start..<end {
            output[index].cumulativeDescentMeters = 0
        }
    }

    private static func cumulativeGainLoss(
        _ policy: EngineElevationProfilePolicy, _ output: inout MutableSpan<EngineElevationProfileSample>
    ) {
        let count = output.count
        var ascent = 0.0
        var descent = 0.0
        var signed = 0.0
        var intervals = 0.0
        var cursor = 0
        while cursor < count {
            let runID = output[cursor].runIdentifier
            let start = cursor
            cursor += 1
            if runID < 0 {
                output[start].setCumulative(ascent: ascent, descent: descent, signed: signed, intervals: intervals)
                continue
            }
            while cursor < count && output[cursor].runIdentifier == runID {
                cursor += 1
            }
            let end = cursor
            if output[start].reliableRunIdentifier < 0 || !output[start].hasCorrectedAltitude {
                for index in start..<end {
                    output[index].setCumulative(ascent: ascent, descent: descent, signed: signed, intervals: intervals)
                }
                continue
            }

            let first = output[start].correctedAltitudeMeters
            var trend = 0 // Unknown (0), rising (1), falling (-1).
            var pivot = first
            var extreme = first
            var committedAscent = ascent
            var committedDescent = descent
            var previous = first

            for index in start..<end {
                guard output[index].hasCorrectedAltitude else { continue }
                let altitude = output[index].correctedAltitudeMeters
                if index > start {
                    signed += altitude - previous
                    intervals += 1
                }
                previous = altitude

                advanceTrend(
                    altitude, policy, trend: &trend, pivot: &pivot, extreme: &extreme,
                    committedAscent: &committedAscent, committedDescent: &committedDescent
                )
                let provisionalAscent = trend == 1 ? positivePart(extreme - pivot) : 0
                let provisionalDescent = trend == -1 ? positivePart(pivot - extreme) : 0
                output[index].setCumulative(ascent: committedAscent + provisionalAscent,
                                            descent: committedDescent + provisionalDescent,
                                            signed: signed, intervals: intervals)
            }

            ascent = output[end - 1].cumulativeAscentMeters
            descent = output[end - 1].cumulativeDescentMeters
        }
    }

    /// One altitude of the deadband trend of a reliable run. `trend` is unknown
    /// (0), rising (1) or falling (-1). A move of at least the deadband away from
    /// `pivot` sets the first trend; a reversal of at least the deadband from
    /// `extreme` commits the ascent or descent from `pivot` to `extreme`.
    @inline(__always)
    private static func advanceTrend(
        _ altitude: Double, _ policy: EngineElevationProfilePolicy, trend: inout Int,
        pivot: inout Double, extreme: inout Double, committedAscent: inout Double, committedDescent: inout Double
    ) {
        switch trend {
        case 0:
            if altitude - pivot >= policy.gainLossDeadbandMeters {
                trend = 1
                extreme = altitude
            } else if pivot - altitude >= policy.gainLossDeadbandMeters {
                trend = -1
                extreme = altitude
            }
        case 1:
            if altitude > extreme {
                extreme = altitude
            } else if extreme - altitude >= policy.gainLossDeadbandMeters {
                committedAscent += positivePart(extreme - pivot)
                pivot = extreme
                trend = -1
                extreme = altitude
            }
        default:
            if altitude < extreme {
                extreme = altitude
            } else if altitude - extreme >= policy.gainLossDeadbandMeters {
                committedDescent += positivePart(pivot - extreme)
                pivot = extreme
                trend = 1
                extreme = altitude
            }
        }
    }
}

extension EngineElevationProfileSample {
    fileprivate mutating func setCumulative(ascent: Double, descent: Double, signed: Double, intervals: Double) {
        cumulativeAscentMeters = ascent
        cumulativeDescentMeters = descent
        cumulativeSignedChangeMeters = signed
        reliableIntervalCount = intervals
    }
}
