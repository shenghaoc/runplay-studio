import Foundation

/// Safe display formatters for workout metrics.
///
/// All formatters guard against NaN, infinity, negative values where
/// inappropriate, and nil inputs. Returns a human-readable fallback
/// string instead of crashing or emitting "nan"/"inf".
///
/// Display text follows a locale: numbers, decimal separators, and unit
/// symbols come from Foundation's measurement and number format styles, so
/// "5.00 km" reads "5.00公里" in Simplified Chinese and "5,00 km" in German.
/// `locale` defaults to the app's current locale; exports and tests may pin
/// one. Units Foundation does not model — beats and steps per minute — come
/// from Core's String Catalog. Clock-style durations and paces (`1:02:05`,
/// `5:30`) are locale-neutral and stay digit-colon-digit everywhere.
///
/// Values round half away from zero ("10.05 km" shows "10.1 km"), the rule
/// readers expect; Foundation's default would round half to even.
///
/// `formatNumber` is the locale-invariant CSV number format.
public enum DisplayFormatter {

    // MARK: - Duration

    /// Format elapsed seconds as MM:SS, or H:MM:SS from one hour.
    public static func formatDuration(_ seconds: Double?) -> String {
        guard let value = seconds,
              value.isFinite,
              value >= 0,
              value < Double(Int.max)
        else { return "--:--" }
        let pattern: Duration.TimeFormatStyle.Pattern = value < 3_600
            ? .minuteSecond(padMinuteToLength: 2, roundFractionalSeconds: .down)
            : .hourMinuteSecond(padHourToLength: 1, roundFractionalSeconds: .down)
        return clockText(value, pattern: pattern)
    }

    /// A time as digits and colons in every language: some locales write
    /// other digits or "1.05", so the locale is fixed.
    private static func clockText(_ seconds: Double, pattern: Duration.TimeFormatStyle.Pattern) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: pattern).locale(Locale(identifier: "en_US_POSIX")))
    }

    /// Minutes and seconds as M:SS, rounded down. The minutes run on above an
    /// hour ("65:00"), as in a pace.
    public static func formatMinutesSeconds(_ seconds: Double) -> String {
        clockText(seconds, pattern: .minuteSecond(padMinuteToLength: 1, roundFractionalSeconds: .down))
    }

    /// Format elapsed seconds as M:SS, or H:MM:SS from one hour. Unlike
    /// `formatDuration`, minutes below an hour are not padded.
    public static func formatElapsed(_ seconds: Double?) -> String {
        guard let value = seconds,
              value.isFinite,
              value >= 0,
              value < Double(Int.max)
        else { return "--:--" }
        return value < 3_600 ? formatMinutesSeconds(value) : formatDuration(value)
    }

    /// Whole minutes, with hours from one hour, rounded down ("12 min",
    /// "1 hr 12 min", "1小时12分钟").
    public static func formatHoursMinutes(_ seconds: Double, locale: Locale? = nil) -> String {
        unitsText(
            .seconds(seconds), units: seconds < 3_600 ? [.minutes] : [.hours, .minutes],
            fractionalPart: .hide(rounded: .down), locale: locale
        )
    }

    /// Minutes that run on above an hour, with fixed decimals ("90 min", "1.5 min").
    public static func formatMinutes(_ minutes: Double, fractionDigits: Int = 0, locale: Locale? = nil) -> String {
        // Rounded before the seconds: 2.05 * 60 is a little less than 123.
        let scale = pow(10, Double(fractionDigits))
        let rounded = (minutes * scale).rounded(.toNearestOrAwayFromZero) / scale
        return unitsText(
            .seconds(rounded * 60), units: [.minutes],
            fractionalPart: .show(length: fractionDigits, rounded: .toNearestOrAwayFromZero), locale: locale
        )
    }

    /// A zero is shown, so an exact hour reads "1 hr 0 min".
    private static func unitsText(
        _ duration: Duration,
        units: Set<Duration.UnitsFormatStyle.Unit>,
        fractionalPart: Duration.UnitsFormatStyle.FractionalPartDisplayStrategy,
        locale: Locale?
    ) -> String {
        duration.formatted(
            .units(
                allowed: units, width: .condensedAbbreviated,
                zeroValueUnits: .show(length: 1), fractionalPart: fractionalPart
            )
            .locale(locale ?? .autoupdatingCurrent)
        )
    }

    // MARK: - Pace

    /// Format pace in seconds per kilometer as M:SS followed by the locale's
    /// per-kilometre suffix ("5:30 /km", "5:30 /公里").
    public static func formatPace(_ paceSecondsPerKm: Double?, locale: Locale? = nil) -> String {
        "\(formatPaceShort(paceSecondsPerKm)) \(perKilometerSuffix(locale: locale))"
    }

    /// Format pace in seconds per kilometer as M:SS (no "/km" suffix, for narrow table contexts).
    public static func formatPaceShort(_ paceSecondsPerKm: Double?) -> String {
        guard let value = paceSecondsPerKm,
              value.isFinite,
              value > 0,
              value < Double(Int.max)
        else { return "--:--" }
        return formatMinutesSeconds(value)
    }

    /// The suffix that turns a M:SS value into a pace: "/" plus the locale's
    /// abbreviated kilometre symbol ("/km", "/公里").
    public static func perKilometerSuffix(locale: Locale? = nil) -> String {
        "/" + unitSymbol(UnitLength.kilometers, fallback: "km", locale: locale)
    }

    /// The locale's symbol for one of the app's unit tokens ("km", "m",
    /// "s/km", "bpm", "W", …), for axis titles and spoken chart summaries.
    ///
    /// The tokens themselves are identifiers that metric code matches on, so
    /// they stay English; only what is shown or spoken is localized. Unknown
    /// tokens are returned unchanged.
    public static func unitSymbol(forToken token: String, locale: Locale? = nil) -> String {
        switch token {
        case "km": return unitSymbol(UnitLength.kilometers, fallback: token, locale: locale)
        case "m": return unitSymbol(UnitLength.meters, fallback: token, locale: locale)
        case "mm": return unitSymbol(UnitLength.millimeters, fallback: token, locale: locale)
        case "ms": return unitSymbol(UnitDuration.milliseconds, fallback: token, locale: locale)
        case "W": return unitSymbol(UnitPower.watts, fallback: token, locale: locale)
        case "m/s": return unitSymbol(UnitSpeed.metersPerSecond, fallback: token, locale: locale)
        case "km/h": return unitSymbol(UnitSpeed.kilometersPerHour, fallback: token, locale: locale)
        case "s/km":
            return unitSymbol(UnitDuration.seconds, fallback: "s", locale: locale)
                + perKilometerSuffix(locale: locale)
        case "bpm": return coreLocalized("bpm", locale: locale)
        case "spm": return coreLocalized("spm", locale: locale)
        default: return token
        }
    }

    // MARK: - Distance

    /// Format distance in meters as km with 2 decimal places.
    public static func formatDistanceKm(_ meters: Double?, locale: Locale? = nil) -> String {
        guard let value = meters, value.isFinite, value >= 0 else {
            return placeholder(UnitLength.kilometers, fallback: "--- km", locale: locale)
        }
        return measurement(value / 1000.0, UnitLength.kilometers, fractionDigits: 2, locale: locale)
    }

    /// Format distance in meters as km with `fractionDigits` decimals, signed
    /// ("+1.23 km") when `signed` is true. Negative values are allowed.
    public static func formatKilometers(
        _ meters: Double?,
        fractionDigits: Int,
        signed: Bool = false,
        locale: Locale? = nil
    ) -> String {
        guard let value = meters, value.isFinite else {
            return placeholder(UnitLength.kilometers, fallback: "--- km", locale: locale)
        }
        return measurement(value / 1000.0, UnitLength.kilometers, fractionDigits: fractionDigits, signed: signed, locale: locale)
    }

    /// Format a length in whole (or `fractionDigits`) meters, signed when
    /// `signed` is true ("12 m", "+12 m", "12米"). Negative values are allowed.
    public static func formatMeters(
        _ meters: Double?,
        fractionDigits: Int = 0,
        signed: Bool = false,
        locale: Locale? = nil
    ) -> String {
        guard let value = meters, value.isFinite else {
            return placeholder(UnitLength.meters, fallback: "--- m", locale: locale)
        }
        return measurement(value, UnitLength.meters, fractionDigits: fractionDigits, signed: signed, locale: locale)
    }

    /// A plain number with `fractionDigits` decimals in the locale's digits
    /// and separators ("1.23", "1,23"), for values whose unit is written
    /// once elsewhere ("1.23 / 5.00 km").
    public static func formatDecimal(_ value: Double, fractionDigits: Int, locale: Locale? = nil) -> String {
        guard value.isFinite else { return "---" }
        return value.formatted(
            .number.precision(.fractionLength(fractionDigits)).rounded(rule: .toNearestOrAwayFromZero)
                .locale(locale ?? .autoupdatingCurrent)
        )
    }

    /// Format distance in meters, showing km for >= 1000m and m otherwise.
    public static func formatDistance(_ meters: Double?, locale: Locale? = nil) -> String {
        guard let value = meters, value.isFinite, value >= 0 else { return "---" }
        if value >= 1000 {
            return measurement(value / 1000, UnitLength.kilometers, fractionDigits: 1, locale: locale)
        }
        return measurement(value, UnitLength.meters, fractionDigits: 0, locale: locale)
    }

    // MARK: - Elevation

    /// Format elevation in meters.
    public static func formatElevation(_ meters: Double?, locale: Locale? = nil) -> String {
        guard let value = meters, value.isFinite else {
            return placeholder(UnitLength.meters, fallback: "--- m", locale: locale)
        }
        return measurement(value, UnitLength.meters, fractionDigits: 0, locale: locale)
    }

    /// Format elevation delta with +/- sign.
    public static func formatElevationDelta(_ meters: Double?, locale: Locale? = nil) -> String {
        guard let value = meters, value.isFinite else { return "" }
        return measurement(value, UnitLength.meters, fractionDigits: 0, signed: true, locale: locale)
    }

    // MARK: - Heart Rate

    /// Format heart rate in beats per minute ("146 bpm", "146 次/分").
    public static func formatHeartRate(_ bpm: Double?, locale: Locale? = nil) -> String {
        let number = bpm.flatMap { $0.isFinite ? wholeNumber($0, locale: locale) : nil } ?? "---"
        return coreLocalized("\(number) bpm", locale: locale)
    }

    /// Format a signed heart-rate difference ("+5 bpm", "-3 次/分").
    public static func formatHeartRateDelta(_ bpm: Double?, locale: Locale? = nil) -> String {
        guard let value = bpm, value.isFinite else {
            return coreLocalized("\("---") bpm", locale: locale)
        }
        let number = value.formatted(
            .number.precision(.fractionLength(0)).rounded(rule: .toNearestOrAwayFromZero)
                .sign(strategy: .always()).locale(locale ?? .autoupdatingCurrent)
        )
        return coreLocalized("\(number) bpm", locale: locale)
    }

    // MARK: - Speed

    /// Format speed in meters per second.
    public static func formatSpeed(_ mps: Double?, locale: Locale? = nil) -> String {
        guard let value = mps, value.isFinite, value >= 0 else {
            return placeholder(UnitSpeed.metersPerSecond, fallback: "--- m/s", locale: locale)
        }
        return measurement(value, UnitSpeed.metersPerSecond, fractionDigits: 1, locale: locale)
    }

    // MARK: - Cadence

    /// Format cadence in steps per minute ("180 spm", "180 步/分").
    public static func formatCadence(_ spm: Double?, locale: Locale? = nil) -> String {
        let number = spm.flatMap { $0.isFinite && $0 >= 0 ? wholeNumber($0, locale: locale) : nil } ?? "---"
        return coreLocalized("\(number) spm", locale: locale)
    }

    // MARK: - Power

    /// Format running power in watts.
    public static func formatPower(_ watts: Double?, locale: Locale? = nil) -> String {
        guard let value = watts, value.isFinite, value >= 0 else {
            return placeholder(UnitPower.watts, fallback: "--- W", locale: locale)
        }
        return measurement(value, UnitPower.watts, fractionDigits: 0, locale: locale)
    }

    // MARK: - Running dynamics

    /// Format ground contact time in milliseconds.
    public static func formatGroundContactTime(_ milliseconds: Double?, locale: Locale? = nil) -> String {
        guard let value = milliseconds, value.isFinite, value >= 0 else {
            return placeholder(UnitDuration.milliseconds, fallback: "--- ms", locale: locale)
        }
        return measurement(value, UnitDuration.milliseconds, fractionDigits: 0, locale: locale)
    }

    /// Format vertical oscillation in millimeters.
    public static func formatVerticalOscillation(_ millimeters: Double?, locale: Locale? = nil) -> String {
        guard let value = millimeters, value.isFinite, value >= 0 else {
            return placeholder(UnitLength.millimeters, fallback: "--- mm", locale: locale)
        }
        return measurement(value, UnitLength.millimeters, fractionDigits: 1, locale: locale)
    }

    /// Format vertical ratio in percent.
    public static func formatVerticalRatio(_ percent: Double?, locale: Locale? = nil) -> String {
        formatPercent(percent, locale: locale)
    }

    /// Format stance time balance in percent.
    public static func formatStanceTimeBalance(_ percent: Double?, locale: Locale? = nil) -> String {
        formatPercent(percent, locale: locale)
    }

    /// Format step length in meters.
    public static func formatStepLength(_ meters: Double?, locale: Locale? = nil) -> String {
        guard let value = meters, value.isFinite, value >= 0 else {
            return placeholder(UnitLength.meters, fallback: "--- m", locale: locale)
        }
        return measurement(value, UnitLength.meters, fractionDigits: 2, locale: locale)
    }

    // MARK: - Numbers

    /// Safely format a Double for CSV/display, returning empty string for non-finite values.
    ///
    /// Locale-invariant on purpose: CSV exports are a machine-readable schema.
    public static func formatNumber(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        if value == value.rounded() && abs(value) < 1e10 {
            return value.fixedPointText(fractionDigits: 0)
        }
        return value.fixedPointText(fractionDigits: 2)
    }

    /// Format a signed duration delta without unsafe conversion of huge finite
    /// values. Positive and negative labels describe the primary value.
    ///
    /// `suffix` follows the clock value ("+0:12 /km slower"); pass
    /// `perKilometerSuffix()` for pace deltas. Labels default to Core's
    /// localized "slower"/"faster".
    public static func formatSignedDurationDelta(
        _ delta: Double?,
        suffix: String? = nil,
        positiveLabel: String? = nil,
        negativeLabel: String? = nil,
        locale: Locale? = nil
    ) -> String {
        guard let delta,
              delta.isFinite,
              abs(delta) < Double(Int.max)
        else {
            return coreLocalized("N/A", locale: locale)
        }

        let suffixText = suffix.map { " \($0)" } ?? ""
        if abs(delta) < 0.5 {
            let value = "0:00\(suffixText)"
            return coreLocalized("\(value) even", locale: locale)
        }

        let sign = delta > 0 ? "+" : "-"
        let value = "\(sign)\(formatMinutesSeconds(abs(delta).rounded()))\(suffixText)"
        let label = delta > 0
            ? positiveLabel ?? coreLocalized("slower", locale: locale)
            : negativeLabel ?? coreLocalized("faster", locale: locale)
        // Value, then the localized word for its direction: "+0:12 slower",
        // "+0:12 更慢".
        return "\(value) \(label)"
    }

    // MARK: - Locale-aware building blocks

    /// Percent with one decimal ("7.5%").
    private static func formatPercent(_ percent: Double?, locale: Locale?) -> String {
        guard let value = percent, value.isFinite, value >= 0 else { return "--- %" }
        return (value / 100).formatted(
            .percent.precision(.fractionLength(1)).rounded(rule: .toNearestOrAwayFromZero)
                .locale(locale ?? .autoupdatingCurrent)
        )
    }

    /// A whole number in the locale's digits and grouping ("146", "1,234").
    private static func wholeNumber(_ value: Double, locale: Locale?) -> String {
        return value.formatted(
            .number.precision(.fractionLength(0)).rounded(rule: .toNearestOrAwayFromZero)
                .locale(locale ?? .autoupdatingCurrent)
        )
    }

    /// A measurement with a fixed number of fraction digits and the locale's
    /// abbreviated unit ("5.00 km", "5.00公里", "12公尺").
    private static func measurement<UnitType: Dimension>(
        _ value: Double,
        _ unit: UnitType,
        fractionDigits: Int,
        signed: Bool = false,
        locale: Locale?
    ) -> String {
        var number = FloatingPointFormatStyle<Double>.number
            .precision(.fractionLength(fractionDigits))
            .rounded(rule: .toNearestOrAwayFromZero)
        if signed {
            number = number.sign(strategy: .always())
        }
        return Measurement(value: value, unit: unit).formatted(
            .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: number)
                .locale(locale ?? .autoupdatingCurrent)
        )
    }

    /// The locale's placeholder for a missing measurement: its unit pattern
    /// with the number replaced by "---" ("--- km", "---公里").
    private static func placeholder<UnitType: Dimension>(
        _ unit: UnitType,
        fallback: String,
        locale: Locale?
    ) -> String {
        let resolved = locale ?? .autoupdatingCurrent
        let zero = Measurement(value: 0, unit: unit).formatted(
            .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0)))
                .locale(resolved)
        )
        let digit = 0.formatted(.number.locale(resolved))
        guard let range = zero.range(of: digit) else { return fallback }
        return zero.replacingCharacters(in: range, with: "---")
    }

    /// The locale's abbreviated symbol for `unit` ("km", "公里").
    private static func unitSymbol<UnitType: Dimension>(
        _ unit: UnitType,
        fallback: String,
        locale: Locale?
    ) -> String {
        let resolved = locale ?? .autoupdatingCurrent
        let zero = Measurement(value: 0, unit: unit).formatted(
            .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0)))
                .locale(resolved)
        )
        let digit = 0.formatted(.number.locale(resolved))
        guard let range = zero.range(of: digit) else { return fallback }
        let symbol = zero.replacingCharacters(in: range, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return symbol.isEmpty ? fallback : symbol
    }
}
