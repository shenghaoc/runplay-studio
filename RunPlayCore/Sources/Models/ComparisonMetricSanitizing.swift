/// Sanitizers the comparison metric models apply to the values they store.
enum ComparisonMetricSanitizing {
    /// The value when finite, raised to 0 when negative; 0 when not finite.
    static func nonNegativeFinite(_ value: Double) -> Double {
        value.isFinite ? max(0, value) : 0
    }

    /// The value when present and finite, else nil.
    static func finiteOptional(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    /// The value when present, finite, and not negative, else nil. A negative
    /// value is rejected, not raised to 0.
    static func nonNegativeFiniteOptional(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    /// The value when present, finite, and above 0, else nil.
    static func positiveFiniteOptional(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }
}
