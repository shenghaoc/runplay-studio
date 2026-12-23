import Testing
@testable import RunPlayCore

private let quietNaN = Double.nan
private let positiveInfinity = Double.infinity
private let negativeInfinity = -Double.infinity
private let latitudeJustAboveMaximum = 90.0.nextUp
private let latitudeJustBelowMinimum = (-90.0).nextDown
private let longitudeJustAboveMaximum = 180.0.nextUp
private let longitudeJustBelowMinimum = (-180.0).nextDown

private func within(_ value: Double, _ lower: Double, _ upper: Double) -> Bool {
    value.isFinite && value >= lower && value <= upper
}

private func closeTo(_ value: Double, _ expected: Double, _ tolerance: Double) -> Bool {
    value.isFinite && abs(value - expected) <= tolerance
}

private func valid(_ latitude: Double, _ longitude: Double) -> Bool {
    GeoDistance.isValidCoordinate(lat: latitude, lon: longitude)
}

private struct ProjectedMeters {
    let xMeters: Double
    let zMeters: Double
}

private func project(_ lat: Double, _ lon: Double, _ centerLat: Double, _ centerLon: Double) -> ProjectedMeters {
    let local = GeoDistance.latLonToMeters(lat: lat, lon: lon, centerLat: centerLat, centerLon: centerLon)
    return ProjectedMeters(xMeters: local.x, zMeters: local.z)
}

/// The Swift two-value equivalent of the former C++ standard-layout check.
@Test func testLocalMetersValueLayout() {
    #expect(MemoryLayout<(x: Double, z: Double)>.size == 2 * MemoryLayout<Double>.size)
}

@Test func run_coordinate_validation_tests() {
    // Inclusive range boundaries: each bound of each field once. The fields do not interact.
    #expect(valid(-90.0, -180.0), "(-90, -180) must be inclusive")
    #expect(valid(90.0, 180.0), "(90, 180) must be inclusive")

    // Signed zero must behave exactly like positive zero.
    #expect(valid(-0.0, -0.0), "negative zero must be valid")
    #expect((-0.0).sign == .minus, "the negative zero fixture must really be signed")

    // Just outside the inclusive ranges.
    #expect(
        !valid(latitudeJustBelowMinimum, 0.0),
        "latitude just below -90 must be rejected")
    #expect(
        !valid(latitudeJustAboveMaximum, 0.0),
        "latitude just above 90 must be rejected")
    #expect(
        !valid(0.0, longitudeJustBelowMinimum),
        "longitude just below -180 must be rejected")
    #expect(
        !valid(0.0, longitudeJustAboveMaximum),
        "longitude just above 180 must be rejected")

    // Non-finite values: NaN and each infinity once, each field once.
    #expect(!valid(quietNaN, 0.0), "NaN latitude must be rejected")
    #expect(!valid(0.0, quietNaN), "NaN longitude must be rejected")
    #expect(
        !valid(positiveInfinity, 0.0),
        "positive infinity latitude must be rejected")
    #expect(
        !valid(0.0, negativeInfinity),
        "negative infinity longitude must be rejected")
}

@Test func run_projection_tests() {
    // The centre projects to the origin.
    let center = project(1.35, 103.8, 1.35, 103.8)
    #expect(center.xMeters == 0.0, "the centre must project to x = 0")
    #expect(center.zMeters == 0.0, "the centre must project to z = 0")

    // Directional signs.
    #expect(
        project(1.35, 103.79, 1.35, 103.8).xMeters < 0.0,
        "a point west of the centre must have negative x")
    #expect(
        project(1.34, 103.8, 1.35, 103.8).zMeters < 0.0,
        "a point south of the centre must have negative z")

    // Axis isolation.
    let latitudeOnly =
        project(1.36, 103.8, 1.35, 103.8)
    #expect(
        latitudeOnly.xMeters == 0.0,
        "an unchanged longitude must produce exactly zero x")
    #expect(latitudeOnly.zMeters > 0.0, "a point north of the centre must have positive z")
    let longitudeOnly =
        project(1.35, 103.81, 1.35, 103.8)
    #expect(
        longitudeOnly.zMeters == 0.0,
        "an unchanged latitude must produce exactly zero z")
    #expect(longitudeOnly.xMeters > 0.0, "a point east of the centre must have positive x")

    // Equatorial centre: cos(0) is exactly 1, so the coefficients reduce to
    // 111412.84 - 93.5 m per degree of longitude and
    // 111132.92 - 559.82 + 1.175 m per degree of latitude.
    let equatorial =
        project(0.001, 0.001, 0.0, 0.0)
    #expect(
        closeTo(equatorial.xMeters, 0.001 * (111412.84 - 93.5), 1.0e-6),
        "an equatorial centre must use the documented longitude coefficients")
    #expect(
        closeTo(equatorial.zMeters, 0.001 * (111132.92 - 559.82 + 1.175), 1.0e-6),
        "an equatorial centre must use the documented latitude coefficients")

    // High-latitude centre: meridians converge while the metres per degree of
    // latitude grows toward the poles.
    let highLatitude =
        project(71.001, 25.001, 71.0, 25.0)
    #expect(
        within(highLatitude.xMeters, 36.0, 36.7),
        "a 0.001 degree longitude step at 71N must be about 36.4 m")
    #expect(
        within(highLatitude.zMeters, 111.3, 111.8),
        "a 0.001 degree latitude step at 71N must be about 111.6 m")

    // Non-finite inputs propagate instead of being silently repaired.
    let nanLatitude =
        project(quietNaN, 0.0, 0.0, 0.0)
    #expect((nanLatitude.zMeters).isNaN, "a NaN latitude must propagate into z")
    #expect(
        nanLatitude.xMeters == 0.0,
        "a NaN latitude must leave an unchanged longitude at zero x")
    let infiniteLongitude =
        project(0.0, positiveInfinity, 0.0, 0.0)
    #expect(
        (infiniteLongitude.xMeters).isInfinite && infiniteLongitude.xMeters > 0.0,
        "a positive infinity longitude must propagate into positive infinite x")
    let infiniteCenterLongitude =
        project(0.0, 0.0, 0.0, positiveInfinity)
    #expect(
        (infiniteCenterLongitude.xMeters).isInfinite
            && infiniteCenterLongitude.xMeters < 0.0,
        "an infinite centre longitude must propagate into negative infinite x")
    let nanCenter =
        project(1.0, 1.0, quietNaN, 0.0)
    #expect(
        (nanCenter.xMeters).isNaN && (nanCenter.zMeters).isNaN,
        "a NaN centre latitude must poison both projected axes")

    // Out-of-range inputs are projected, not validated or clamped.
    let unvalidated =
        project(1000.0, 4000.0, 0.0, 0.0)
    #expect(
        (unvalidated.xMeters).isFinite && unvalidated.xMeters > 0.0,
        "the projection must not validate or clamp an out-of-range longitude")
    #expect(
        (unvalidated.zMeters).isFinite && unvalidated.zMeters > 0.0,
        "the projection must not validate or clamp an out-of-range latitude")

    // Antimeridian-adjacent centres are not wrapped: the raw longitude delta is
    // used exactly as supplied.
    let unwrapped =
        project(0.0, -179.9995, 0.0, 179.9995)
    #expect(
        unwrapped.xMeters < -39_000_000.0,
        "the projection must not wrap longitude across the antimeridian")
}
