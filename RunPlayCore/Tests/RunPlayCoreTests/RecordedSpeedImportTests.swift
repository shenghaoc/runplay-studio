import Foundation
import Testing
@testable import RunPlayCore

/// The recorded trackpoint speed of GPX and TCX files, through the importers.
/// Every route moves due north at about 3 m/s with one point each second, so a
/// derived speed is about 3 m/s and differs from every recorded one.
@Suite struct RecordedSpeedImportTests {

    enum Format: CaseIterable, Sendable {
        case gpx, tcx

        /// The usual Garmin extension of this format.
        func speedExtension(_ text: String) -> String {
            switch self {
            case .gpx:
                "<extensions><gpxtpx:TrackPointExtension><gpxtpx:speed>\(text)</gpxtpx:speed>"
                    + "</gpxtpx:TrackPointExtension></extensions>"
            case .tcx:
                "<Extensions><ns3:TPX><ns3:Speed>\(text)</ns3:Speed></ns3:TPX></Extensions>"
            }
        }

        /// Imports a route with one point per element of `pointXML`, which is
        /// the XML added to that point.
        func importRoute(_ pointXML: [String], lapXML: String = "", creator: String = "Test") throws -> RunWorkout {
            let points = pointXML.enumerated().map { index, extra in
                let latitude = 1.3 + Double(index) * 0.00002713
                let time = "2026-07-05T07:00:0\(index)Z"
                return switch self {
                case .gpx:
                    "<trkpt lat=\"\(latitude)\" lon=\"103.8\"><time>\(time)</time>\(extra)</trkpt>"
                case .tcx:
                    "<Trackpoint><Time>\(time)</Time><Position><LatitudeDegrees>\(latitude)</LatitudeDegrees>"
                        + "<LongitudeDegrees>103.8</LongitudeDegrees></Position>\(extra)</Trackpoint>"
                }
            }.joined(separator: "\n")

            switch self {
            case .gpx:
                let xml = """
                <gpx version="1.1" creator="\(creator)" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v2">
                <trk><trkseg>\(points)</trkseg></trk></gpx>
                """
                return try GPXImporter().importWorkout(from: WorkoutImportInput(
                    data: Data(xml.utf8), fileExtension: "gpx", suggestedName: "Run"
                ))
            case .tcx:
                let xml = """
                <TrainingCenterDatabase xmlns:ns3="http://www.garmin.com/xmlschemas/ActivityExtension/v2">
                <Activities><Activity Sport="Running"><Id>2026-07-05T07:00:00Z</Id>
                <Lap StartTime="2026-07-05T07:00:00Z"><TotalTimeSeconds>3</TotalTimeSeconds>
                <MaximumSpeed>4.5</MaximumSpeed><Track>\(points)</Track>\(lapXML)</Lap>
                </Activity></Activities></TrainingCenterDatabase>
                """
                return try TCXImporter().importWorkout(from: WorkoutImportInput(
                    data: Data(xml.utf8), fileExtension: "tcx", suggestedName: "Run"
                ))
            }
        }
    }

    /// Expects each point's speed, where nil is the derived speed, and the
    /// pace of that speed. The first point has no step to derive from, so it
    /// has a speed only when one is recorded, and never a pace.
    private func expectSpeeds(
        _ workout: RunWorkout, _ expected: [Double?], sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let points = workout.routePoints
        try #require(points.count == expected.count, sourceLocation: sourceLocation)
        #expect(points[0].speedMetersPerSecond == expected[0], sourceLocation: sourceLocation)
        for index in points.indices.dropFirst() {
            let speed = try #require(points[index].speedMetersPerSecond, sourceLocation: sourceLocation)
            if let recorded = expected[index] {
                #expect(speed == recorded, "point \(index)", sourceLocation: sourceLocation)
            } else {
                let step = points[index].distanceFromStartMeters - points[index - 1].distanceFromStartMeters
                #expect(abs(speed - step) < 1e-9, "point \(index)", sourceLocation: sourceLocation)
                #expect(abs(speed - 3) < 0.02, "point \(index)", sourceLocation: sourceLocation)
            }
            #expect(points[index].paceSecondsPerKilometer == 1_000 / speed, sourceLocation: sourceLocation)
        }
    }

    // MARK: - Both formats

    struct SpeedRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// The recorded speed text of each point; nil for no speed element.
        let recorded: [String?]
        /// The imported speed of each point; nil for the derived speed.
        let expected: [Double?]
    }

    @Test(arguments: Format.allCases, [
        SpeedRow(
            testDescription: "recorded speeds are kept",
            recorded: ["3.1", "2.9", "3.2", "2.8"], expected: [3.1, 2.9, 3.2, 2.8]
        ),
        SpeedRow(
            testDescription: "a point without speed gets the derived speed",
            recorded: ["3.1", nil, "3.2", "2.8"], expected: [3.1, nil, 3.2, 2.8]
        ),
        SpeedRow(
            testDescription: "a file without speed gets derived speeds",
            recorded: [nil, nil, nil, nil], expected: [nil, nil, nil, nil]
        ),
        SpeedRow(
            testDescription: "an implausible speed is replaced",
            recorded: ["3.1", "25", "3.2", "2.8"], expected: [3.1, nil, 3.2, 2.8]
        ),
        SpeedRow(
            testDescription: "text that is not a number is no speed",
            recorded: ["3.1", "fast", "", "2.8"], expected: [3.1, nil, nil, 2.8]
        ),
    ])
    func recordedSpeedReachesTheRoute(format: Format, row: SpeedRow) throws {
        let workout = try format.importRoute(row.recorded.map { $0.map(format.speedExtension) ?? "" })
        try expectSpeeds(workout, row.expected)
    }

    // MARK: - Where the speed is read from

    struct PlaceRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let format: Format
        /// The XML of the second of three points; the others have no speed.
        let pointXML: String
        /// The second point's speed; nil for the derived speed.
        let expected: Double?
    }

    @Test(arguments: [
        PlaceRow(
            testDescription: "GPX TrackPointExtension", format: .gpx,
            pointXML: Format.gpx.speedExtension("3.2"), expected: 3.2
        ),
        PlaceRow(
            testDescription: "GPX direct child of trkpt", format: .gpx,
            pointXML: "<speed>3.4</speed>", expected: 3.4
        ),
        PlaceRow(
            testDescription: "GPX both, direct child first", format: .gpx,
            pointXML: "<speed>3.4</speed>" + Format.gpx.speedExtension("3.2"), expected: 3.2
        ),
        PlaceRow(
            testDescription: "GPX both, extension first", format: .gpx,
            pointXML: Format.gpx.speedExtension("3.2") + "<speed>3.4</speed>", expected: 3.2
        ),
        PlaceRow(
            testDescription: "GPX unknown extension", format: .gpx,
            pointXML: "<extensions><v:Data><v:speed>10.8</v:speed></v:Data></extensions>", expected: nil
        ),
        PlaceRow(
            testDescription: "GPX bare speed in extensions", format: .gpx,
            pointXML: "<extensions><speed>10.8</speed></extensions>", expected: nil
        ),
        PlaceRow(
            testDescription: "GPX unknown extension nested in TrackPointExtension", format: .gpx,
            pointXML: "<extensions><gpxtpx:TrackPointExtension><gpxtpx:Extensions><v:speed>10.8</v:speed>"
                + "</gpxtpx:Extensions></gpxtpx:TrackPointExtension></extensions>",
            expected: nil
        ),
        PlaceRow(
            testDescription: "TCX TPX without a prefix", format: .tcx,
            pointXML: "<Extensions><TPX><Speed>3.2</Speed></TPX></Extensions>", expected: 3.2
        ),
        PlaceRow(
            testDescription: "TCX unknown extension", format: .tcx,
            pointXML: "<Extensions><v:Data><v:Speed>10.8</v:Speed></v:Data></Extensions>", expected: nil
        ),
    ])
    func speedIsReadOnlyFromKnownPlaces(_ row: PlaceRow) throws {
        let workout = try row.format.importRoute(["", row.pointXML, ""])
        try expectSpeeds(workout, [nil, row.expected, nil])
    }

    /// The extensions Apple Health writes for a route point. The accuracies and
    /// the course are not speeds.
    private static func appleExtensions(speed: String) -> String {
        "<extensions><speed>\(speed)</speed><course>12.5</course><hAcc>1.9</hAcc><vAcc>1.4</vAcc></extensions>"
    }

    @Test(arguments: [
        ("Apple Health Export", [3.1, 2.9, 3.2, 2.8]),
        ("Another App", [nil, nil, nil, nil]),
    ] as [(String, [Double?])])
    func bareExtensionSpeedIsReadOnlyFromAppleHealth(creator: String, expected: [Double?]) throws {
        let workout = try Format.gpx.importRoute(
            ["3.1", "2.9", "3.2", "2.8"].map(Self.appleExtensions), creator: creator
        )
        try expectSpeeds(workout, expected)
    }

    @Test func appleHealthSpeedDeeperInTheExtensionsIsIgnored() throws {
        let nested = "<extensions><v:Data><extensions><speed>10.8</speed></extensions></v:Data></extensions>"
        let workout = try Format.gpx.importRoute(["", nested, ""], creator: "Apple Health Export")
        try expectSpeeds(workout, [nil, nil, nil])
    }

    /// The lap's `MaximumSpeed` and a lap extension stay out of the route, and
    /// `MaximumSpeed` stays in the lap's reported metrics.
    @Test func tcxLapSpeedsDoNotReachTrackpoints() throws {
        let workout = try Format.tcx.importRoute(
            ["", "", ""],
            lapXML: "<Extensions><ns3:LX><ns3:AvgSpeed>4.1</ns3:AvgSpeed></ns3:LX>"
                + "<ns3:TPX><ns3:Speed>4.2</ns3:Speed></ns3:TPX></Extensions>"
        )
        try expectSpeeds(workout, [nil, nil, nil])
        #expect(workout.recordedLaps.first?.reportedMetrics?.maximumSpeedMetersPerSecond == 4.5)
    }
}
