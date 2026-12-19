import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayPlatform

@Suite struct FITScalingCaseTests {
    /// One former test: its name, the raw FIT value, the converted value and the tolerance.
    struct Row<Raw: Sendable>: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let raw: Raw
        let expected: Double
        let accuracy: Double

        init(_ name: String, _ raw: Raw, _ expected: Double, accuracy: Double) {
            testDescription = name
            self.raw = raw
            self.expected = expected
            self.accuracy = accuracy
        }
    }

    @Test(arguments: [
        Row<Int32>("testSemicirclesToDegreesZero", 0, 0, accuracy: 0.0001),
        // 90 degrees = 2^30 semicircles (since max semicircles = 2^31 = 180°)
        Row<Int32>("testSemicirclesToDegreesPositive90", Int32(1 << 30), 90, accuracy: 0.0001),
        // Negative semicircles for western/southern hemispheres
        Row<Int32>("testSemicirclesToDegreesNegative", -(1 << 30), -90, accuracy: 0.0001),
    ])
    func semicirclesToDegrees(_ row: Row<Int32>) {
        #expect(abs(FITParser.semicirclesToDegrees(row.raw) - row.expected) <= row.accuracy)
    }

    @Test(arguments: [
        // FIT epoch is 1989-12-31 00:00:00 UTC (631065600 Unix timestamp)
        Row<UInt32>("testTimestampToDateEpoch", 0, 631065600, accuracy: 0.001),
        Row<UInt32>("testTimestampToDateOneSecond", 1, 631065601, accuracy: 0.001),
    ])
    func timestampToDate(_ row: Row<UInt32>) {
        #expect(abs(FITParser.timestampToDate(row.raw).timeIntervalSince1970 - row.expected) <= row.accuracy)
    }

    @Test(arguments: [
        // 0 / 5.0 - 500 = -500
        Row<UInt16>("testScaledAltitudeToMetersZero", 0, -500, accuracy: 0.001),
        // 100m: (100 + 500) * 5 = 3000
        Row<UInt16>("testScaledAltitudeToMeters100m", 3000, 100, accuracy: 0.001),
    ])
    func scaledAltitudeToMeters(_ row: Row<UInt16>) {
        #expect(abs(FITParser.scaledAltitudeToMeters(row.raw) - row.expected) <= row.accuracy)
    }

    @Test(arguments: [
        Row<UInt32>("testScaledDistanceToMetersZero", 0, 0, accuracy: 0.001),
        // 1 km = 1000m * 100 = 100000
        Row<UInt32>("testScaledDistanceToMeters1km", 100000, 1000, accuracy: 0.001),
    ])
    func scaledDistanceToMeters(_ row: Row<UInt32>) {
        #expect(abs(FITParser.scaledDistanceToMeters(row.raw) - row.expected) <= row.accuracy)
    }

    @Test(arguments: [
        Row<UInt16>("testScaledSpeedToMPSZero", 0, 0, accuracy: 0.001),
        // 5:00/km = 3.333 m/s → 3333 scaled
        Row<UInt16>("testScaledSpeedToMPS5minKm", 3333, 3.333, accuracy: 0.01),
    ])
    func scaledSpeedToMPS(_ row: Row<UInt16>) {
        #expect(abs(FITParser.scaledSpeedToMPS(row.raw) - row.expected) <= row.accuracy)
    }
}
