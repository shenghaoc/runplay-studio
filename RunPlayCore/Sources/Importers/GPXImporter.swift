import Foundation

/// Imports workouts from GPX (GPS Exchange Format) files.
///
/// Supports GPX track data only (`<trk>` > `<trkseg>` > `<trkpt>`).
/// - `<wpt>` (waypoint) elements are ignored.
/// - `<rte>` / `<rtept>` (route) elements are not supported.
/// - Each `<trkseg>` starts a new `routeSegmentIndex`.
/// - Recorded speed (m/s) comes from a `TrackPointExtension` (Garmin v2), or
///   else from a `<speed>` that is a direct child of `<trkpt>` (GPX 1.0). An
///   Apple Health export writes it directly in the point's `<extensions>`.
public struct GPXImporter: WorkoutImporting {
    public init() {}
    public var supportedExtensions: [String] { ["gpx"] }

    public func importWorkout(from url: URL) throws -> RunWorkout {
        let source = try localFileSource(at: url)
        return try importWorkout(data: source.data, suggestedName: source.suggestedName)
    }

    public func importWorkout(from input: WorkoutImportInput) throws -> RunWorkout {
        let source = try inMemorySource(input)
        return try importWorkout(data: source.data, suggestedName: source.suggestedName)
    }

    func importWorkout(
        data: Data,
        suggestedName: String,
        maxRoutePointCount: Int = WorkoutImportResourceLimits.maxRoutePointCount
    ) throws -> RunWorkout {
        let parsed = try parseGPXData(data, maxRoutePointCount: maxRoutePointCount)
        let rawSegments = parsed.segments
        let allRawPoints = rawSegments.flatMap(\.points)
        guard !allRawPoints.isEmpty else {
            throw WorkoutImportError.missingData(coreLocalized("No GPS route data found in this GPX file"))
        }
        var invalidCoordinatePointCount = 0
        for point in allRawPoints {
            if !GeoDistance.isValidCoordinate(lat: point.lat, lon: point.lon) {
                invalidCoordinatePointCount += 1
            }
        }

        // Build RoutePoints with segment indexes, preserving raw timestamps.
        var routePoints: [RoutePoint] = []
        var rawTimestamps: [Date?] = []
        var segmentIndex = 0

        for segment in rawSegments {
            guard !segment.points.isEmpty else {
                segmentIndex += 1
                continue
            }

            let validSegmentPoints = segment.points.filter {
                GeoDistance.isValidCoordinate(lat: $0.lat, lon: $0.lon)
            }
            guard !validSegmentPoints.isEmpty else {
                segmentIndex += 1
                continue
            }

            for raw in validSegmentPoints {
                let point = RoutePoint(
                    timestamp: Date.distantPast,
                    latitude: raw.lat,
                    longitude: raw.lon,
                    altitudeMeters: raw.ele,
                    distanceFromStartMeters: 0,
                    elapsedSeconds: 0,
                    speedMetersPerSecond: raw.speed,
                    heartRateBPM: raw.hr,
                    cadence: raw.cad,
                    routeSegmentIndex: segmentIndex
                )
                routePoints.append(point)
                rawTimestamps.append(raw.time)
            }
            segmentIndex += 1
        }

        guard !routePoints.isEmpty else {
            throw WorkoutImportError.missingData(coreLocalized("No valid coordinates found in GPX file"))
        }

        // Resolve timestamps globally (segments may share a continuous timeline).
        guard let resolvedTimestamps = RouteTimestampResolver.resolve(rawTimestamps),
              let startDate = resolvedTimestamps.first else {
            throw WorkoutImportError.missingData(coreLocalized("GPX file has no timestamps; cannot compute pace or duration"))
        }

        // Apply resolved timestamps and compute elapsed.
        for i in routePoints.indices {
            routePoints[i].timestamp = resolvedTimestamps[i]
            routePoints[i].elapsedSeconds = resolvedTimestamps[i].timeIntervalSince(startDate)
        }

        let metadata = WorkoutMetadata(
            name: suggestedName,
            activityType: "running",
            startDate: routePoints.first?.timestamp,
            endDate: routePoints.last?.timestamp,
            recordedUTCOffsetSeconds: parsed.firstUTCOffsetSeconds
        )

        // GPX track import does not define device laps in the supported subset.
        // recordedLaps remains empty; trkseg boundaries are route segments only.
        var workout = RunWorkout(
            metadata: metadata,
            source: .gpx,
            routePoints: routePoints,
            recordedLaps: []
        )

        let analyzer = WorkoutAnalyzer()
        try analyzer.normalizeAndAnalyze(
            &workout,
            distancePolicy: .computeFromCoordinates,
            sourceInvalidCoordinatePointCount: invalidCoordinatePointCount
        )

        return workout
    }
}

// MARK: - GPX XML Parser

/// A single parsed trackpoint from GPX.
private struct RawGPXPoint {
    var lat: Double
    var lon: Double
    var ele: Double?
    var time: Date?
    var hr: Double?
    var cad: Double?
    var speed: Double?
}

/// A track segment containing ordered trackpoints.
private struct RawGPXSegment {
    var points: [RawGPXPoint]
}

/// GPX XML parser.
///
/// Parses the GPX hierarchy: `gpx > trk > trkseg > trkpt`.
/// Uses `shouldProcessNamespaces = false` and strips prefixes from element
/// names so both `<hr>` and `<gpxtpx:hr>` match by local name.
private class GPXXMLParser: NSObject, XMLParserDelegate {
    private let data: Data
    private var segments: [RawGPXSegment] = []

    // Hierarchy tracking
    private var inTrackSegment = false
    private var inTrackpoint = false

    // Current trackpoint state
    private var currentLat: Double?
    private var currentLon: Double?
    private var currentEle: Double?
    private var currentTime: Date?
    private var currentHR: Double?
    private var currentCad: Double?
    private var currentExtensionSpeed: Double?
    private var currentDirectSpeed: Double?
    /// Local names of the open elements, from the current `<trkpt>` inwards.
    private var openTrackpointElements: [String] = []

    // Current segment points accumulator
    private var currentSegmentPoints: [RawGPXPoint] = []

    // Character accumulation
    private var currentText: String = ""

    // Running `<trkpt>` total across every `<trkseg>`. The parse aborts on the
    // first point past the limit so an oversized route is never fully built.
    private var trackpointCount = 0
    private var limitError: WorkoutResourceLimitError?
    /// The task that parses was cancelled; the parse was aborted.
    private var wasCancelled = false
    private var startedTrackpointCount = 0

    private var hasReadRoot = false
    /// Apple Health wrote the file, so a `<speed>` directly in a trackpoint's
    /// `<extensions>` is in m/s.
    private var isAppleHealthExport = false

    /// UTC offset of the first `<time>` text that carries one.
    private(set) var firstUTCOffsetSeconds: Int?

    private let maxRoutePointCount: Int

    init(data: Data, maxRoutePointCount: Int) {
        self.data = data
        self.maxRoutePointCount = maxRoutePointCount
    }

    func parse() throws -> [RawGPXSegment] {
        let parser = XMLParser(data: data)
        // XMLParser.delegate is unowned(unsafe); self outlives the synchronous parse().
        unsafe parser.delegate = self
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false

        let parsed = parser.parse()
        if wasCancelled {
            throw CancellationError()
        }
        if let limitError {
            throw limitError
        }
        guard parsed else {
            throw WorkoutImportError.parsingError(coreLocalized("This GPX file could not be read. Try re-exporting it."))
        }

        return segments
    }

    /// Strip namespace prefix from element name.  `gpxtpx:hr` → `hr`.
    private func localName(_ elementName: String) -> String {
        if let idx = elementName.firstIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...])
        }
        return elementName
    }

    // MARK: - XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String]
    ) {
        currentText = ""
        let name = localName(elementName)
        if !hasReadRoot {
            hasReadRoot = true
            isAppleHealthExport = name == "gpx" && attributes["creator"] == "Apple Health Export"
        }

        switch name {
        case "trkseg":
            inTrackSegment = true
            currentSegmentPoints = []
        case "trkpt":
            // A cancelled import stops here and not at the end of the file.
            // Outside a task nothing is ever cancelled.
            if startedTrackpointCount.isMultiple(of: XMLWorkoutParseCancellation.trackpointStride), Task.isCancelled {
                wasCancelled = true
                parser.abortParsing()
                return
            }
            startedTrackpointCount += 1
            inTrackpoint = true
            currentLat = attributes["lat"].flatMap(Double.init)
            currentLon = attributes["lon"].flatMap(Double.init)
            currentEle = nil
            currentTime = nil
            currentHR = nil
            currentCad = nil
            currentExtensionSpeed = nil
            currentDirectSpeed = nil
            openTrackpointElements.removeAll(keepingCapacity: true)
        default:
            break
        }
        if inTrackpoint {
            openTrackpointElements.append(name)
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?
    ) {
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = localName(elementName)

        if inTrackpoint {
            openTrackpointElements.removeLast()
            switch name {
            case "ele":
                currentEle = Double(text)
            case "time":
                currentTime = parseISO8601(text)
                // Only text that parsed as an instant may supply an offset;
                // punctuation in unparseable text is not a designator.
                if currentTime != nil, firstUTCOffsetSeconds == nil {
                    firstUTCOffsetSeconds = WorkoutTimestampOffsetScanner.utcOffsetSeconds(inISO8601Text: text)
                }
            case "hr":
                currentHR = Double(text)
            case "cad":
                currentCad = Double(text)
            case "speed":
                recordSpeed(Double(text))
            case "trkpt":
                if let lat = currentLat, let lon = currentLon {
                    trackpointCount += 1
                    if trackpointCount > maxRoutePointCount {
                        limitError = .routePointLimitExceeded(
                            count: trackpointCount,
                            limit: maxRoutePointCount
                        )
                        parser.abortParsing()
                        return
                    }
                    currentSegmentPoints.append(RawGPXPoint(
                        lat: lat,
                        lon: lon,
                        ele: currentEle,
                        time: currentTime,
                        hr: currentHR,
                        cad: currentCad,
                        speed: currentExtensionSpeed ?? currentDirectSpeed
                    ))
                }
                inTrackpoint = false
            default:
                break
            }
        }

        switch name {
        case "trkseg":
            // Finalize segment — only if it contained trackpoints.
            if inTrackSegment {
                segments.append(RawGPXSegment(points: currentSegmentPoints))
                currentSegmentPoints = []
                inTrackSegment = false
            }
        default:
            break
        }
    }

    /// Keeps the speed that just closed only from the places where the unit is
    /// known to be m/s. Any other `<speed>`, such as one in another vendor's
    /// extension, can be in km/h.
    private func recordSpeed(_ speed: Double?) {
        if openTrackpointElements.last == "TrackPointExtension"
            || (isAppleHealthExport && openTrackpointElements == ["trkpt", "extensions"]) {
            currentExtensionSpeed = speed
        } else if openTrackpointElements.last == "trkpt" {
            currentDirectSpeed = speed
        }
    }

    // MARK: - Date Parsing

    private func parseISO8601(_ string: String) -> Date? {
        XMLWorkoutTimestampParser.date(from: string)
    }
}

// MARK: - Data-based parsing entry point

private func parseGPXData(
    _ data: Data,
    maxRoutePointCount: Int
) throws -> (segments: [RawGPXSegment], firstUTCOffsetSeconds: Int?) {
    let parser = GPXXMLParser(data: data, maxRoutePointCount: maxRoutePointCount)
    let segments = try parser.parse()
    return (segments, parser.firstUTCOffsetSeconds)
}
