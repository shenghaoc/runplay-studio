import RealModule
import Foundation
import Testing
@testable import RunPlayCore

/// `RoutePoint.demAltitudeMeters` is derived data added beside the recorded
/// altitude. Uncorrected points omit the key, and route geometry must not
/// change because the field is present; only elevation analysis reads it.
@Suite struct RoutePointDEMAltitudeCodingTests {
    // MARK: - Encoding


    @Test func testCorrectedPointAddsOnlyTheDEMKey() throws {
        let uncorrected = makePoint(demAltitudeMeters: nil)
        let corrected = makePoint(demAltitudeMeters: 48.625)
        let encoder = Self.libraryStoreEncoder()

        let uncorrectedObject = try jsonObject(encoder.encode(uncorrected))
        let correctedObject = try jsonObject(encoder.encode(corrected))

        #expect(
            Set(correctedObject.keys).subtracting(uncorrectedObject.keys) == ["demAltitudeMeters"]
        )
        #expect((correctedObject["demAltitudeMeters"] as? Double) == 48.625)
        #expect((correctedObject["altitudeMeters"] as? Double) == 41.5)
    }

    @Test func testDEMAltitudeRoundTripsBesideRecordedAltitude() throws {
        let point = makePoint(demAltitudeMeters: -12.375)
        let decoded = try Self.libraryStoreDecoder().decode(
            RoutePoint.self,
            from: Self.libraryStoreEncoder().encode(point)
        )

        #expect(decoded == point)
        #expect(decoded.demAltitudeMeters == -12.375)
        #expect(decoded.altitudeMeters == 41.5, "DEM elevation never replaces recorded altitude")
    }

    // MARK: - Optional DEM key

    @Test func testPointJSONWithoutDEMKeyDecodesAsNil() throws {
        let legacyJSON = """
        {
          "id": "3A0D9E55-7B0B-4E53-9A51-6F3B3C2D1E0F",
          "timestamp": 700000000,
          "latitude": 1.25,
          "longitude": -103.5,
          "altitudeMeters": 12.5,
          "distanceFromStartMeters": 100,
          "elapsedSeconds": 25,
          "routeSegmentIndex": 1
        }
        """
        let point = try JSONDecoder().decode(RoutePoint.self, from: Data(legacyJSON.utf8))

        #expect(point.demAltitudeMeters == nil)
        #expect(point.altitudeMeters == 12.5)
    }


    // MARK: - Route geometry never reads the new field; elevation analysis does

    @Test func testRouteQualityGeometryIgnoresAndPreservesDEMAltitude() throws {
        var baseline: [RoutePoint] = []
        for index in 0..<12 {
            let step: Double = Double(index)
            // Point 6 is an isolated 5 km teleport the processor rejects.
            let north: Double = index == 6 ? 5_000 : step * 10
            let seconds: TimeInterval = 900_000_000 + step
            let latitude: Double = 1.3 + north / 111_132
            let altitude: Double = 20 + step
            baseline.append(RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: seconds),
                latitude: latitude,
                longitude: 103.8,
                altitudeMeters: altitude,
                distanceFromStartMeters: 0,
                elapsedSeconds: step,
                horizontalAccuracy: 5
            ))
        }
        var withDEM = baseline
        for index in withDEM.indices where !index.isMultiple(of: 3) {
            let step: Double = Double(index)
            let demAltitude: Double = 300 - step * 7.25
            withDEM[index].demAltitudeMeters = demAltitude
        }

        let processor = RouteQualityProcessor()
        let expected = try processor.process(baseline)
        let actual = try processor.process(withDEM)

        #expect(expected.diagnostics.discardedCoordinatePointCount == 1, "the fixture rejects its teleport")
        #expect(actual.diagnostics.invalidCoordinatePointCount == expected.diagnostics.invalidCoordinatePointCount)
        #expect(actual.diagnostics.discardedCoordinatePointCount == expected.diagnostics.discardedCoordinatePointCount)
        #expect(actual.diagnostics.inferredRouteGapCount == expected.diagnostics.inferredRouteGapCount)
        #expect(actual.diagnostics.invalidSourceSpeedSampleCount == expected.diagnostics.invalidSourceSpeedSampleCount)
        #expect(actual.distanceSource == expected.distanceSource)
        #expect(actual.distanceProvenance == expected.distanceProvenance)
        #expect(actual.analysisWarnings == expected.analysisWarnings)
        #expect(actual.routePoints.map(\.id) == expected.routePoints.map(\.id))
        // Bit-identical when run alone, but concurrent CLLocation distances
        // differ (swift-numerics isApproximatelyEqual). Largest relative difference
        // measured over 1,280 concurrent runs: 0.000122 (0.0039 m); tolerance
        // 0.0002.
        let actualDistances = actual.routePoints.map(\.distanceFromStartMeters)
        let expectedDistances = expected.routePoints.map(\.distanceFromStartMeters)
        #expect(actualDistances.count == expectedDistances.count)
        #expect(Swift.zip(actualDistances, expectedDistances).allSatisfy {
            $0.isApproximatelyEqual(to: $1, relativeTolerance: 0.0002)
        })
        #expect(actual.routePoints.map(\.routeSegmentIndex) == expected.routePoints.map(\.routeSegmentIndex))
        // The elevation half of route quality is the one reader, by design.
        #expect(
            actual.elevationProfile.samples.map(\.sourceAltitudeIsDEM) == actual.routePoints.map { $0.demAltitudeMeters != nil }
        )
        #expect(actual.elevationProfile.samples == ElevationProfile(routePoints: actual.routePoints).samples)

        let demByID = Dictionary(uniqueKeysWithValues: withDEM.map { ($0.id, $0.demAltitudeMeters) })
        for point in actual.routePoints {
            #expect(point.demAltitudeMeters == (demByID[point.id] ?? nil), "retained points keep their DEM value")
        }
    }

    @Test func testInterpolatedPointCarriesInterpolatedDEMAltitude() throws {
        let points = [
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 0),
                latitude: 1.3,
                longitude: 103.8,
                altitudeMeters: 10,
                demAltitudeMeters: 100,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0
            ),
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 10),
                latitude: 1.301,
                longitude: 103.8,
                altitudeMeters: 20,
                demAltitudeMeters: 120,
                distanceFromStartMeters: 100,
                elapsedSeconds: 10
            ),
        ]

        let midpoint = try #require(RoutePointInterpolator.point(at: 25, in: points))
        #expect(try abs(#require(midpoint.demAltitudeMeters) - 105) <= 1e-9)
        #expect(try abs(#require(midpoint.altitudeMeters) - 12.5) <= 1e-9)
    }

    // MARK: - Helpers

    private func makePoint(demAltitudeMeters: Double?) -> RoutePoint {
        RoutePoint(
            id: UUID(uuidString: "6C1B2E9A-3F4D-4B8E-9C7A-1D2E3F4A5B6C")!,
            // Whole seconds: the library store's ISO-8601 strategy writes no
            // fractional seconds, and this suite is about DEM altitude.
            timestamp: Date(timeIntervalSinceReferenceDate: 812_345_678),
            latitude: 1.2875,
            longitude: 103.8515625,
            altitudeMeters: 41.5,
            demAltitudeMeters: demAltitudeMeters,
            distanceFromStartMeters: 1_234.5,
            elapsedSeconds: 456.25,
            speedMetersPerSecond: 3.5,
            heartRateBPM: 152,
            cadence: 178,
            powerWatts: 250,
            horizontalAccuracy: 4.5,
            routeSegmentIndex: 2
        )
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// The exact encoder configuration `FileWorkoutLibraryStore` writes with.
    private static func libraryStoreEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func libraryStoreDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
