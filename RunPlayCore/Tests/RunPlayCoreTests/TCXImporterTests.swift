import Foundation
import Testing
@testable import RunPlayCore

/// `TCXImporter` parsing: trackpoint distance and time, document shape, track
/// and lap boundaries, recorded laps. The sample fixture is the committed file
/// `RunPlayStudio/Resources/fixtures/sample-run.tcx`, read by path.
@Suite struct TCXImporterTests {

    let importer = TCXImporter()

    // MARK: - Fixture Loading

    /// One import of the sample fixture. Every assertion reads that one
    /// workout.
    @Test func testTCXFixtureLoadsSuccessfully() throws {
        let url = try fixtureURL("sample-run")
        var workout = try importer.importWorkout(from: url)
        #expect(workout.source == .tcx)
        #expect(workout.summary.totalDistanceMeters > 0)
        #expect(workout.summary.totalElapsedSeconds > 0)
        #expect(workout.metadata.startDate != nil)
        #expect(!workout.metadata.activityType.isEmpty)

        // Route points: ordered and finite.
        let points = workout.routePoints
        #expect(points.count >= 20, "Should have at least 20 trackpoints")
        for i in 1..<points.count {
            #expect(
                points[i].timestamp.timeIntervalSince1970 >= points[i-1].timestamp.timeIntervalSince1970,
                "Timestamps should be monotonic at index \(i)"
            )
            #expect(
                points[i].distanceFromStartMeters >= points[i-1].distanceFromStartMeters,
                "Cumulative distance should be nondecreasing at index \(i)"
            )
        }
        for point in points {
            #expect(point.latitude.isFinite, "Latitude should be finite")
            #expect(point.longitude.isFinite, "Longitude should be finite")
            #expect(point.distanceFromStartMeters.isFinite, "Distance should be finite")
            #expect(point.elapsedSeconds.isFinite, "Elapsed should be finite")

            if let alt = point.altitudeMeters {
                #expect(alt.isFinite, "Altitude should be finite")
            }
            if let hr = point.heartRateBPM {
                #expect(hr.isFinite, "HR should be finite")
            }
        }

        // Every trackpoint field of the fixture reaches the route points.
        #expect(points.contains { $0.altitudeMeters != nil }, "Should have elevation data")
        #expect(points.contains { $0.heartRateBPM != nil }, "Should have heart rate data")
        #expect(points.contains { $0.cadence != nil }, "Should have cadence data")

        // The imported workout feeds segment detection and split generation.
        let segments = SegmentDetector.detectSegments(from: workout)
        #expect(!segments.isEmpty, "Should detect segments")

        let analyzer = WorkoutAnalyzer()
        analyzer.analyze(&workout)

        #expect(!workout.splits.isEmpty, "Should generate splits")
        for split in workout.splits {
            #expect(split.paceSecondsPerKilometer > 0, "Split pace should be positive")
            #expect(split.paceSecondsPerKilometer.isFinite, "Split pace should be finite")
        }
    }

    // MARK: - Edge Cases

    @Test func testTCXMissingDistanceFallsBackToComputed() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                    <AltitudeMeters>12.0</AltitudeMeters>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2976</LatitudeDegrees><LongitudeDegrees>103.7774</LongitudeDegrees></Position>
                    <AltitudeMeters>15.0</AltitudeMeters>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2986</LatitudeDegrees><LongitudeDegrees>103.7784</LongitudeDegrees></Position>
                    <AltitudeMeters>18.0</AltitudeMeters>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let url = try createTempTCX(tcx)
        let workout = try importer.importWorkout(from: url)

        #expect(workout.routePoints.count == 3)
        #expect(workout.summary.totalDistanceMeters > 0, "Should compute distance from coordinates")
    }

    @Test func testTCXFirstNonzeroDistanceIsRebased() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                    <DistanceMeters>50</DistanceMeters>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2976</LatitudeDegrees><LongitudeDegrees>103.7774</LongitudeDegrees></Position>
                    <DistanceMeters>150</DistanceMeters>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let url = try createTempTCX(tcx)
        let workout = try importer.importWorkout(from: url)

        #expect(abs(workout.routePoints[0].distanceFromStartMeters - 0) <= 0.001)
        #expect(abs(workout.routePoints[1].distanceFromStartMeters - 100) <= 0.001)
    }

    @Test func testTCXDecreasingSuppliedDistanceFallsBackToCoordinates() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                    <DistanceMeters>1000</DistanceMeters>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2970</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                    <DistanceMeters>900</DistanceMeters>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:20.000Z</Time>
                    <Position><LatitudeDegrees>1.2974</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                    <DistanceMeters>1100</DistanceMeters>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let workout = try importer.importWorkout(from: createTempTCX(tcx))

        #expect(workout.routeDistanceSource == .coordinateDerived)
        #expect((workout.routePoints.last?.distanceFromStartMeters ?? 0) > 80)
    }

    @Test func testTCXPartialMissingTimesAreInterpolated() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Position><LatitudeDegrees>1.2976</LatitudeDegrees><LongitudeDegrees>103.7774</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:20.000Z</Time>
                    <Position><LatitudeDegrees>1.2986</LatitudeDegrees><LongitudeDegrees>103.7784</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let url = try createTempTCX(tcx)
        let workout = try importer.importWorkout(from: url)

        #expect(workout.routePoints.count == 3)
        #expect(abs(workout.routePoints[1].elapsedSeconds - 10) <= 0.001)
        #expect(abs(workout.routePoints[2].elapsedSeconds - 20) <= 0.001)
    }

    @Test func testTCXMissingHRDoesNotCrash() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2976</LatitudeDegrees><LongitudeDegrees>103.7774</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let url = try createTempTCX(tcx)
        let workout = try importer.importWorkout(from: url)

        #expect(workout.routePoints.count == 2)
        #expect(!workout.hasHeartRateData)
    }

    @Test func testTCXMalformedXMLThrowsError() {
        let tcx = "this is not valid xml at all"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("malformed.tcx")
        try? tcx.write(to: url, atomically: true, encoding: .utf8)

        let error = #expect(throws: (any Error).self) {
            try importer.importWorkout(from: url)
        }
        if let error {
            #expect(error is WorkoutImportError, "Should throw WorkoutImportError")
        }
    }

    @Test func testTCXEmptyFileThrowsError() {
        let tcx = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><TrainingCenterDatabase></TrainingCenterDatabase>"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("empty.tcx")
        try? tcx.write(to: url, atomically: true, encoding: .utf8)

        let error = #expect(throws: (any Error).self) {
            try importer.importWorkout(from: url)
        }
        if let error {
            #expect(error is WorkoutImportError, "Should throw WorkoutImportError")
        }
    }

    // MARK: - Timestamp Parsing

    @Test func testTCXInvalidTimestampRejectsFile() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>not-a-date</Id>
              <Lap StartTime="not-a-date">
                <Track>
                  <Trackpoint>
                    <Time>not-a-date</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>also-not-a-date</Time>
                    <Position><LatitudeDegrees>1.2976</LatitudeDegrees><LongitudeDegrees>103.7774</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let url = try createTempTCX(tcx)
        let error = #expect(throws: (any Error).self) {
            try importer.importWorkout(from: url)
        }
        if let error {
            if case WorkoutImportError.missingData = error {} else {
                Issue.record("Expected missingData error, got \(error)")
            }
        }
    }

    // MARK: - Segment-Aware Tests

    @Test func testTCXDistanceIsRebasedPerTrack() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                    <DistanceMeters>1000</DistanceMeters>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2970</LatitudeDegrees><LongitudeDegrees>103.7770</LongitudeDegrees></Position>
                    <DistanceMeters>1050</DistanceMeters>
                  </Trackpoint>
                </Track>
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:40:00.000Z</Time>
                    <Position><LatitudeDegrees>1.3000</LatitudeDegrees><LongitudeDegrees>103.7800</LongitudeDegrees></Position>
                    <DistanceMeters>500</DistanceMeters>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:40:10.000Z</Time>
                    <Position><LatitudeDegrees>1.3010</LatitudeDegrees><LongitudeDegrees>103.7810</LongitudeDegrees></Position>
                    <DistanceMeters>550</DistanceMeters>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let tempURL = try createTempTCX(tcx)
        let workout = try importer.importWorkout(from: tempURL)

        #expect(workout.routePoints.count == 4)

        // First track: rebased from 1000 → starts at 0, second point at ~50
        #expect(abs(workout.routePoints[0].distanceFromStartMeters - 0) <= 0.01)
        #expect(abs(workout.routePoints[1].distanceFromStartMeters - 50) <= 1)

        // Second track: cumulative distance continues from prior segment end (~50).
        // The sanitizer adds computed distance from coordinates on top.
        let seg2Start = workout.routePoints[2].distanceFromStartMeters
        #expect(seg2Start >= 49, "Second segment should continue from prior end")

        // Distance should be monotonically non-decreasing across segments.
        #expect(
            workout.routePoints[3].distanceFromStartMeters >= seg2Start,
            "Distance should not decrease across segments"
        )
    }

    @Test func testTCXNoPhantomDistanceAcrossLaps() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2970</LatitudeDegrees><LongitudeDegrees>103.7770</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
              <!-- Far-away lap -->
              <Lap StartTime="2026-07-05T08:00:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T08:00:00.000Z</Time>
                    <Position><LatitudeDegrees>2.0000</LatitudeDegrees><LongitudeDegrees>104.0000</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T08:00:10.000Z</Time>
                    <Position><LatitudeDegrees>2.0010</LatitudeDegrees><LongitudeDegrees>104.0010</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let tempURL = try createTempTCX(tcx)
        let workout = try importer.importWorkout(from: tempURL)

        #expect(workout.routePoints.count == 4)
        // Total distance should not include the ~100km GPS gap between laps.
        let totalDistance = workout.routePoints.last!.distanceFromStartMeters
        #expect(totalDistance < 1000, "Total distance should not include GPS gap")
    }

    @Test func testTCXMultipleGPSActivitiesThrowsError() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
            <Activity Sport="Running">
              <Id>2026-07-05T08:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T08:30:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T08:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.3000</LatitudeDegrees><LongitudeDegrees>103.7800</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let tempURL = try createTempTCX(tcx)
        let error = #expect(throws: (any Error).self) {
            try importer.importWorkout(from: tempURL)
        }
        if let error {
            if case WorkoutImportError.invalidFormat = error {} else {
                Issue.record("Expected invalidFormat error for multiple activities, got \(error)")
            }
        }
    }

    // MARK: - Recorded laps

    @Test func testTCXSeamlessLapsRemainOneRouteSegment() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <TotalTimeSeconds>20</TotalTimeSeconds>
                <DistanceMeters>200</DistanceMeters>
                <Intensity>Active</Intensity>
                <TriggerMethod>Manual</TriggerMethod>
                <AverageHeartRateBpm><Value>140</Value></AverageHeartRateBpm>
                <MaximumHeartRateBpm><Value>150</Value></MaximumHeartRateBpm>
                <Cadence>85</Cadence>
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                    <DistanceMeters>0</DistanceMeters>
                    <HeartRateBpm><Value>140</Value></HeartRateBpm>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:20.000Z</Time>
                    <Position><LatitudeDegrees>1.2970</LatitudeDegrees><LongitudeDegrees>103.7770</LongitudeDegrees></Position>
                    <DistanceMeters>200</DistanceMeters>
                    <HeartRateBpm><Value>145</Value></HeartRateBpm>
                  </Trackpoint>
                </Track>
              </Lap>
              <Lap StartTime="2026-07-05T07:30:20.000Z">
                <TotalTimeSeconds>20</TotalTimeSeconds>
                <DistanceMeters>200</DistanceMeters>
                <TriggerMethod>Distance</TriggerMethod>
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:20.000Z</Time>
                    <Position><LatitudeDegrees>1.2970</LatitudeDegrees><LongitudeDegrees>103.7770</LongitudeDegrees></Position>
                    <DistanceMeters>0</DistanceMeters>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:40.000Z</Time>
                    <Position><LatitudeDegrees>1.2974</LatitudeDegrees><LongitudeDegrees>103.7776</LongitudeDegrees></Position>
                    <DistanceMeters>200</DistanceMeters>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let workout = try importer.importWorkout(from: createTempTCX(tcx))

        #expect(workout.recordedLaps.count == 2)
        #expect(workout.recordedLaps[0].trigger == .manual)
        #expect(workout.recordedLaps[1].trigger == .distance)
        #expect(workout.recordedLaps[0].reportedMetrics?.averageHeartRateBPM == 140)
        #expect(workout.recordedLaps[0].reportedMetrics?.distanceMeters == 200)
        #expect(workout.recordedLaps[0].reportedMetrics?.rawIntensityValue == "Active")

        // Seamless lap boundary must not create a route gap.
        let segments = Set(workout.routePoints.map(\.routeSegmentIndex))
        #expect(segments.count == 1, "Seamless laps should remain one route segment")

        // Active time must not lose time at the lap boundary.
        #expect(abs(workout.summary.totalElapsedSeconds - 40) <= 0.5)
        #expect(abs(workout.summary.totalActiveSeconds - 40) <= 0.5)
        #expect(abs(workout.summary.totalPausedSeconds - 0) <= 0.5)
        #expect(abs((workout.routePoints.last?.distanceFromStartMeters ?? -1) - 400) <= 0.5)
    }

    @Test func testTCXMultiTrackPauseCreatesRouteGap() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <TotalTimeSeconds>620</TotalTimeSeconds>
                <TriggerMethod>Manual</TriggerMethod>
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2970</LatitudeDegrees><LongitudeDegrees>103.7770</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:40:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2972</LatitudeDegrees><LongitudeDegrees>103.7772</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:40:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2976</LatitudeDegrees><LongitudeDegrees>103.7778</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let workout = try importer.importWorkout(from: createTempTCX(tcx))
        let segments = Set(workout.routePoints.map(\.routeSegmentIndex))
        #expect(segments.count > 1, "Long multi-track pause should create a route gap")
        // First track: segment 0. Second track: segment 1.
        #expect(workout.routePoints.map(\.routeSegmentIndex) == [0, 0, 1, 1])
        #expect(workout.recordedLaps.count == 1)
        #expect(workout.summary.totalPausedSeconds > 0)
    }

    @Test func testTCXLapSummaryDoesNotReplaceCanonicalMetrics() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <TotalTimeSeconds>20</TotalTimeSeconds>
                <DistanceMeters>99999</DistanceMeters>
                <TriggerMethod>Manual</TriggerMethod>
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                    <DistanceMeters>0</DistanceMeters>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:20.000Z</Time>
                    <Position><LatitudeDegrees>1.2970</LatitudeDegrees><LongitudeDegrees>103.7770</LongitudeDegrees></Position>
                    <DistanceMeters>200</DistanceMeters>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let workout = try importer.importWorkout(from: createTempTCX(tcx))
        #expect(workout.recordedLaps.count == 1)
        #expect(workout.recordedLaps[0].reportedMetrics?.distanceMeters == 99_999)
        #expect(workout.recordedLaps[0].distanceMeters < 1_000)
    }

    @Test func testTCXLapTotalDefinesBoundaryAfterLastTrackpoint() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <TotalTimeSeconds>20</TotalTimeSeconds>
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2970</LatitudeDegrees><LongitudeDegrees>103.7770</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
              <Lap>
                <TotalTimeSeconds>10</TotalTimeSeconds>
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:20.000Z</Time>
                    <Position><LatitudeDegrees>1.2974</LatitudeDegrees><LongitudeDegrees>103.7776</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:30.000Z</Time>
                    <Position><LatitudeDegrees>1.2978</LatitudeDegrees><LongitudeDegrees>103.7782</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let workout = try importer.importWorkout(from: createTempTCX(tcx))

        // The second lap has no StartTime, so the first lap's end comes from its
        // TotalTimeSeconds (20 s), not from its last trackpoint (10 s).
        #expect(workout.recordedLaps.count == 2)
        #expect(workout.recordedLapDiagnostics.malformedLapCount == 0)
        #expect(abs(workout.recordedLaps[0].endElapsedSeconds - 20) <= 0.001)
        #expect(abs(workout.recordedLaps[0].elapsedSeconds - 20) <= 0.001)
    }

    @Test func testMalformedTCXLapIsDiagnosedWithoutRejectingValidRoute() throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap></Lap>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <TotalTimeSeconds>10</TotalTimeSeconds>
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2970</LatitudeDegrees><LongitudeDegrees>103.7770</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let workout = try importer.importWorkout(from: createTempTCX(tcx))

        #expect(!workout.routePoints.isEmpty)
        #expect(workout.recordedLaps.count == 1)
        #expect(workout.recordedLapDiagnostics.sourceLapCount == 2)
        #expect(workout.recordedLapDiagnostics.malformedLapCount == 1)
        #expect(workout.analysisWarnings.contains(.recordedLapsMalformedSkipped))
    }

    // MARK: - Helpers

    // MARK: - Cancellation

    /// A parse in a cancelled task stops and throws cancellation, so a
    /// cancelled batch import does not wait for its files. The same file
    /// parses outside a cancelled task.
    @Test func testTCXParseInACancelledTaskThrowsCancellation() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase><Activities><Activity Sport="Running">
          <Id>2024-01-01T08:00:00Z</Id><Lap StartTime="2024-01-01T08:00:00Z"><Track>
          <Trackpoint><Time>2024-01-01T08:00:00Z</Time><Position><LatitudeDegrees>37.0</LatitudeDegrees><LongitudeDegrees>-122.0</LongitudeDegrees></Position></Trackpoint>
          <Trackpoint><Time>2024-01-01T08:00:30Z</Time><Position><LatitudeDegrees>37.001</LatitudeDegrees><LongitudeDegrees>-122.0</LongitudeDegrees></Position></Trackpoint>
          <Trackpoint><Time>2024-01-01T08:01:00Z</Time><Position><LatitudeDegrees>37.002</LatitudeDegrees><LongitudeDegrees>-122.0</LongitudeDegrees></Position></Trackpoint>
          </Track></Lap></Activity></Activities></TrainingCenterDatabase>
        """
        let input = WorkoutImportInput(data: Data(xml.utf8), fileExtension: "tcx", suggestedName: "Run")
        #expect(try TCXImporter().importWorkout(from: input).routePoints.count == 3)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try TCXImporter().importWorkout(from: input)
        }
        do {
            _ = try await task.value
            Issue.record("a cancelled parse must not return a workout")
        } catch {
            #expect(error is CancellationError, "\(error)")
        }
    }

    /// An inline ATTLIST DTD with a default keyword crashed XMLParser on
    /// Linux (#228). Linux is unsupported; this macOS test pins that the
    /// importer still reads the file, matching the same file without the DTD.
    @Test func testTCXWithInlineAttlistDTDImports() throws {
        let body = """
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2" version="2">
          <Activities>
            <Activity Sport="Running">
              <Id>2026-07-05T07:30:00.000Z</Id>
              <Lap StartTime="2026-07-05T07:30:00.000Z">
                <Track>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:00.000Z</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                    <AltitudeMeters>12.0</AltitudeMeters>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>2026-07-05T07:30:10.000Z</Time>
                    <Position><LatitudeDegrees>1.2976</LatitudeDegrees><LongitudeDegrees>103.7774</LongitudeDegrees></Position>
                    <AltitudeMeters>15.0</AltitudeMeters>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """
        let declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        let dtd = "<!DOCTYPE TrainingCenterDatabase [ <!ATTLIST TrainingCenterDatabase version CDATA #REQUIRED> ]>\n"
        let plain = try importer.importWorkout(from: createTempTCX(declaration + body))
        let withDTD = try importer.importWorkout(from: createTempTCX(declaration + dtd + body))

        #expect(withDTD.routePoints.count == plain.routePoints.count)
        #expect(withDTD.routePoints.map(\.latitude) == plain.routePoints.map(\.latitude))
        #expect(withDTD.routePoints.map(\.longitude) == plain.routePoints.map(\.longitude))
        #expect(withDTD.routePoints.map(\.timestamp) == plain.routePoints.map(\.timestamp))
    }

    private func fixtureURL(_ name: String) throws -> URL {
        let fixturesURL = URL(filePath: #filePath)
            .deletingLastPathComponent()  // RunPlayCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // RunPlayCore
            .deletingLastPathComponent()  // repository root
            .appendingPathComponent("RunPlayStudio")
            .appendingPathComponent("Resources")
            .appendingPathComponent("fixtures")
            .appendingPathComponent("\(name).tcx")

        guard FileManager.default.fileExists(atPath: fixturesURL.path) else {
            Issue.record("Fixture \(name).tcx not found at \(fixturesURL.path)")
            throw WorkoutImportError.fileNotFound(fixturesURL)
        }

        return fixturesURL
    }

    private func createTempTCX(_ xml: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).tcx")
        try xml.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

@Suite struct TCXImporterCaseTests {
    struct TimestampRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// The activity, lap and first trackpoint time.
        let start: String
        /// The second trackpoint time.
        let end: String
        let expectedElapsed: Double
        let accuracy: Double
    }

    @Test(arguments: [
        TimestampRow(
            testDescription: "testTCXStandardTimestampParses",
            start: "2026-07-05T07:30:00Z", end: "2026-07-05T07:35:00Z",
            expectedElapsed: 300, accuracy: 1
        ),
        TimestampRow(
            testDescription: "testTCXFractionalTimestampParses",
            start: "2026-07-05T07:30:00.000Z", end: "2026-07-05T07:35:00.500Z",
            expectedElapsed: 300.5, accuracy: 0.01
        ),
    ])
    func tcxTimestampsParse(_ row: TimestampRow) throws {
        let tcx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>\(row.start)</Id>
              <Lap StartTime="\(row.start)">
                <Track>
                  <Trackpoint>
                    <Time>\(row.start)</Time>
                    <Position><LatitudeDegrees>1.2966</LatitudeDegrees><LongitudeDegrees>103.7764</LongitudeDegrees></Position>
                  </Trackpoint>
                  <Trackpoint>
                    <Time>\(row.end)</Time>
                    <Position><LatitudeDegrees>1.2976</LatitudeDegrees><LongitudeDegrees>103.7774</LongitudeDegrees></Position>
                  </Trackpoint>
                </Track>
              </Lap>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>
        """

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).tcx")
        try tcx.write(to: url, atomically: true, encoding: .utf8)
        let workout = try TCXImporter().importWorkout(from: url)

        #expect(workout.routePoints.count == 2)
        #expect(abs(workout.summary.totalElapsedSeconds - row.expectedElapsed) <= row.accuracy)
    }
}
