import Accelerate
import Foundation

/// Estimates the pace on flat ground that costs as much energy as the pace that
/// was run, from the cost of running on a slope.
///
/// Minetti et al. 2002, "Energy cost of walking and running at extreme uphill
/// and downhill slopes", J Appl Physiol 93:1039–1046. Derived when a run is
/// opened and never stored.
public struct GradeAdjustedPace: Sendable {
    /// The gradients the study tested.
    static let testedGradients = -0.45...0.45

    /// The distance over which one gradient is measured.
    ///
    /// The corrected altitude can still be off by about a metre. The cost curve
    /// bends upward, so noise in the gradient does not average out: it always
    /// adds cost. Over 100 m a metre at each end adds about 0.3%; over 20 m it
    /// would add more than 6%. Longer windows would flatten real hills.
    static let windowMeters = 100.0

    /// The part of a distance that needs a gradient before it gets a value.
    static let minimumCoverage = 0.9

    /// The energy cost of running, in J/kg/m, for each gradient (rise over
    /// distance). Gradients outside the tested range count as its nearest end.
    static func energyCost(ofGradients gradients: [Double]) -> [Double] {
        vDSP.evaluatePolynomial(
            usingCoefficients: [155.4, -30.4, -43.3, 46.3, 19.5, 3.6],
            withVariables: vDSP.clip(gradients, to: testedGradients)
        )
    }

    private struct Window {
        let startMeters: Double
        let endMeters: Double
        /// Flat metres that cost as much energy as a metre at this gradient.
        let flatMetersPerMeter: Double
    }

    private let windows: [Window]

    public init(context: WorkoutAnalysisContext) {
        let timeline = context.timeline
        let profile = context.elevationProfile
        let step = RouteAnalysisBudget.boundedStep(
            preferredStep: Self.windowMeters,
            distanceSpan: timeline.totalDistanceMeters - timeline.startDistanceMeters,
            routePointCount: profile.samples.count
        )
        var measured: [(start: Double, end: Double)] = []
        var gradients: [Double] = []
        for run in profile.reliableDistanceRanges {
            let length = run.upperBound - run.lowerBound
            // Less than half a window is too short to measure a gradient on.
            guard length >= step / 2 else { continue }
            let count = max(1, Int((length / step).rounded()))
            for index in 0..<count {
                let start = run.lowerBound + length * Double(index) / Double(count)
                let end = index == count - 1
                    ? run.upperBound
                    : run.lowerBound + length * Double(index + 1) / Double(count)
                guard let low = profile.correctedAltitude(atDistance: start, boundary: .rangeStart),
                      let high = profile.correctedAltitude(atDistance: end, boundary: .rangeEnd)
                else { continue }
                measured.append((start, end))
                gradients.append((high - low) / (end - start))
            }
        }
        guard !measured.isEmpty else {
            windows = []
            return
        }
        let flatCost = Self.energyCost(ofGradients: [0])[0]
        let costRatios = vDSP.divide(Self.energyCost(ofGradients: gradients), flatCost)
        windows = zip(measured, costRatios).map {
            Window(startMeters: $0.start, endMeters: $0.end, flatMetersPerMeter: $1)
        }
    }

    /// The estimate for a stretch that was run at `pace`, or nil when its
    /// elevation is missing or not reliable enough.
    ///
    /// The covered distance is turned into the flat distance that costs the
    /// same energy; the estimate covers that distance in the same time.
    public func paceSecondsPerKilometer(
        forPace pace: Double, from startMeters: Double, to endMeters: Double
    ) -> Double? {
        guard pace.isFinite, pace > 0, endMeters > startMeters else { return nil }
        var coveredMeters = 0.0
        var equivalentFlatMeters = 0.0
        for window in windows {
            let overlap = min(endMeters, window.endMeters) - max(startMeters, window.startMeters)
            guard overlap > 0 else { continue }
            coveredMeters += overlap
            equivalentFlatMeters += overlap * window.flatMetersPerMeter
        }
        guard equivalentFlatMeters > 0,
              coveredMeters >= (endMeters - startMeters) * Self.minimumCoverage
        else { return nil }
        return pace * coveredMeters / equivalentFlatMeters
    }

    public func paceSecondsPerKilometer(for split: RunSplit) -> Double? {
        paceSecondsPerKilometer(
            forPace: split.paceSecondsPerKilometer,
            from: split.startDistanceMeters,
            to: split.endDistanceMeters
        )
    }

    /// The estimate for the whole run, from its active pace.
    public func paceSecondsPerKilometer(for workout: RunWorkout, timeline: WorkoutTimeline) -> Double? {
        paceSecondsPerKilometer(
            forPace: workout.summary.averagePaceSecondsPerKilometer,
            from: timeline.startDistanceMeters,
            to: timeline.totalDistanceMeters
        )
    }
}
