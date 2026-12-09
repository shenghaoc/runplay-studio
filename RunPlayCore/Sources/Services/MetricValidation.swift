import Foundation

/// Validation helpers for workout metrics.
///
/// Contains range checks and safe formatting for metric values
/// that are not specific to geographic distance calculations.
public enum MetricValidation {

    /// Valid heart rate range for filtering outliers (30-230 bpm).
    public static let validHeartRateRange: ClosedRange<Double> = 30...230

    /// Valid running cadence range in steps per minute. FIT and TCX cadence
    /// fields are byte-sized; the small margin keeps validation format-neutral.
    public static let validCadenceRange: ClosedRange<Double> = 0...300

    /// Valid running power range in watts (0–5,000 W covers running meters
    /// and cycling-scale headroom; negative values are sensor noise).
    public static let validPowerRange: ClosedRange<Double> = 0...5_000

    /// Valid ground contact time range in milliseconds.
    public static let validGroundContactTimeRange: ClosedRange<Double> = 0...1_000

    /// Valid vertical oscillation range in millimeters.
    public static let validVerticalOscillationRange: ClosedRange<Double> = 0...100

    /// Valid vertical ratio range in percent.
    public static let validVerticalRatioRange: ClosedRange<Double> = 0...100

    /// Valid stance time balance range in percent.
    public static let validStanceTimeBalanceRange: ClosedRange<Double> = 0...100

    /// Valid step length range in meters.
    public static let validStepLengthRange: ClosedRange<Double> = 0...5

    /// Check whether a heart rate value is within the valid range.
    public static func isValidHeartRate(_ bpm: Double) -> Bool {
        bpm.isFinite && validHeartRateRange.contains(bpm)
    }

    /// Check whether a cadence value is finite and physically representable by
    /// the supported source formats.
    public static func isValidCadence(_ stepsPerMinute: Double) -> Bool {
        stepsPerMinute.isFinite && validCadenceRange.contains(stepsPerMinute)
    }

    /// Check whether a power value is finite and inside the plausible
    /// running-power range.
    public static func isValidPower(_ watts: Double) -> Bool {
        watts.isFinite && validPowerRange.contains(watts)
    }

    /// Check whether a running-dynamics value is finite and plausible.
    public static func isValidGroundContactTime(_ milliseconds: Double) -> Bool {
        milliseconds.isFinite && validGroundContactTimeRange.contains(milliseconds)
    }

    /// Check whether a running-dynamics value is finite and plausible.
    public static func isValidVerticalOscillation(_ millimeters: Double) -> Bool {
        millimeters.isFinite && validVerticalOscillationRange.contains(millimeters)
    }

    /// Check whether a running-dynamics value is finite and plausible.
    public static func isValidVerticalRatio(_ percent: Double) -> Bool {
        percent.isFinite && validVerticalRatioRange.contains(percent)
    }

    /// Check whether a running-dynamics value is finite and plausible.
    public static func isValidStanceTimeBalance(_ percent: Double) -> Bool {
        percent.isFinite && validStanceTimeBalanceRange.contains(percent)
    }

    /// Check whether a running-dynamics value is finite and plausible.
    public static func isValidStepLength(_ meters: Double) -> Bool {
        meters.isFinite && validStepLengthRange.contains(meters)
    }
}
