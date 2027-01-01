import Foundation
import Testing
@testable import RunPlayCore

/// `ExportService`, `CSVRow`, `ExportFilenameBuilder` and the text of
/// `ExportSummaryCardModel`. The PNG renderer and the bundled demo fixture are
/// tested in RunPlayStudioTests.
@Suite struct ExportServiceTests {

    let exportService = ExportService()

    // MARK: - Splits CSV

    @Test func testSplitsCSVHasHeader() {
        let workout = createSampleWorkout()
        let csv = exportService.generateSplitsCSV(workout: workout)
        let lines = csv.split(separator: "\n").map(String.init)

        #expect(!lines.isEmpty)
        #expect(
            lines[0] == "Split,Start_km,End_km,Distance_km,Elapsed_Duration_s,Active_Duration_s,Moving_Duration_Estimated_s,Stopped_Duration_Estimated_s,Moving_Pace_Estimated_min_km,Active_Pace_min_km,Elapsed_Pace_min_km,Corrected_Elevation_Gain_m,Avg_HR_bpm,Avg_Power_W"
        )
        // Header + data rows
        #expect(lines.count == workout.splits.count + 1)
    }

    // MARK: - Recorded Laps Export

    @Test func testRecordedLapsCSVHasDedicatedSchemaAndSafeTrigger() throws {
        let workout = createRecordedLapWorkout()
        let csv = exportService.generateRecordedLapsCSV(workout: workout)
        let rows = csv.split(separator: "\n").map(String.init)
        let fields = try #require(rows.last).split(
            separator: ",",
            omittingEmptySubsequences: false
        )

        #expect(rows.count == 2)
        #expect(rows[0].hasPrefix("Lap,Trigger,Start_Elapsed_s"))
        #expect(fields.count == 23)
        #expect(rows[1].contains("unknown_tcx_=SUM(A1:A2)"))
        #expect(!rows[1].hasPrefix("="))

        let result = try exportService.exportRecordedLapsCSV(workout: workout)
        #expect(result.format == .recordedLapsCSV)
        #expect(result.filename.contains("recorded-laps"))
        #expect(result.filename.hasSuffix(".csv"))
    }

    @Test func testCombinedCSVIncludesRecordedLapsOnlyWhenPresent() {
        let withLaps = exportService.generateCombinedCSV(
            workout: createRecordedLapWorkout(),
            segments: []
        )
        let withoutLaps = exportService.generateCombinedCSV(
            workout: createSampleWorkout(),
            segments: []
        )

        #expect(withLaps.contains("# Distance Splits"))
        #expect(withLaps.contains("# Recorded Laps"))
        #expect(withLaps.contains("# Segment Highlights"))
        #expect(!withoutLaps.contains("# Recorded Laps"))
    }

    @Test func testJSONAndPNGModelsIncludeRecordedLapProvenance() throws {
        let workout = createRecordedLapWorkout()
        let result = try exportService.exportWorkoutSummaryJSON(workout: workout, segments: [])
        let json = try #require(
            JSONSerialization.jsonObject(with: result.data) as? [String: Any]
        )
        let laps = try #require(json["recordedLaps"] as? [[String: Any]])
        let lap = try #require(laps.first)
        let reported = try #require(lap["reportedMetrics"] as? [String: Any])
        let diagnostics = try #require(json["recordedLapDiagnostics"] as? [String: Any])

        #expect((lap["trigger"] as? String) == "unknown_tcx_=SUM(A1:A2)")
        #expect((reported["rawIntensityValue"] as? String) == "Active")
        #expect((diagnostics["sourceLapCount"] as? Int) == 1)
        #expect(
            ExportSummaryCardModel(workout: workout, segments: []).recordedLapCountText == "Recorded laps: 1"
        )
    }

    @Test func testJSONRecordedLapExportSanitizesMutatedNonFiniteSourceMetrics() throws {
        var workout = createRecordedLapWorkout()
        workout.recordedLaps[0].activeSeconds = .infinity
        workout.recordedLaps[0].reportedMetrics?.distanceMeters = .nan

        let result = try exportService.exportWorkoutSummaryJSON(workout: workout, segments: [])
        let json = try #require(
            JSONSerialization.jsonObject(with: result.data) as? [String: Any]
        )
        let laps = try #require(json["recordedLaps"] as? [[String: Any]])
        let lap = try #require(laps.first)
        let reported = try #require(lap["reportedMetrics"] as? [String: Any])

        #expect((lap["activeDurationSeconds"] as? Double) == 0)
        #expect(reported["distanceMeters"] == nil)
    }

    // MARK: - Segments CSV

    @Test func testSegmentsCSVHasHeader() {
        let segments = createSampleSegments()
        let csv = exportService.generateSegmentsCSV(segments: segments)
        let lines = csv.split(separator: "\n").map(String.init)

        #expect(!lines.isEmpty)
        #expect(lines[0].contains("Type"))
        #expect(lines[0].contains("Title"))
        #expect(lines[0].contains("Pace"))
        #expect(lines[0].contains("Elevation_Metric"))
        #expect(lines[0].contains("Corrected_Elevation_Value_m"))
        // Header + data rows
        #expect(lines.count == segments.count + 1)
    }

    @Test func testSegmentsCSVIncludesAllTypes() {
        let segments = createSampleSegments()
        let csv = exportService.generateSegmentsCSV(segments: segments)

        #expect(csv.contains("fastest400m"))
        #expect(csv.contains("fastest1km"))
        #expect(csv.contains("slowest1km"))
        #expect(csv.contains("biggestClimb"))
        #expect(csv.contains("biggestDescent"))
        #expect(csv.contains("corrected_ascent"))
        #expect(csv.contains("corrected_descent"))
    }

    @Test func testSegmentsCSVExportsDescentAsPositiveCorrectedMagnitude() throws {
        let csv = exportService.generateSegmentsCSV(segments: createSampleSegments())
        let descentRow = try #require(
            csv.split(separator: "\n").map(String.init).first { $0.hasPrefix("biggestDescent,") }
        )
        let fields = descentRow.split(separator: ",", omittingEmptySubsequences: false).map(String.init)

        #expect(fields[11] == "corrected_descent")
        #expect(fields[12] == "30")
    }

    @Test func segmentExportsNameTheClockOfTheirDuration() throws {
        // A pause inside the window: 96 s of running and a 30 s stop.
        func segment(_ type: SegmentType, seconds: Double) -> SegmentHighlight {
            SegmentHighlight(
                type: type, title: "T", subtitle: "S",
                startDistanceMeters: 0, endDistanceMeters: 400,
                startElapsedSeconds: 0, endElapsedSeconds: 126,
                durationSeconds: seconds, distanceMeters: 400, sourcePointRange: 0..<2
            )
        }
        let segments = [segment(.fastest400m, seconds: 126), segment(.slowest1km, seconds: 96)]

        let rows = exportService.generateSegmentsCSV(segments: segments)
            .split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        let column = try #require(rows[0].firstIndex(of: "Duration_s"))
        #expect(rows[0][column...].prefix(3) == ["Duration_s", "Duration_Clock", "Elapsed_Duration_s"])
        #expect(rows[1][column...].prefix(3) == ["126", "elapsed", "126"])
        #expect(rows[2][column...].prefix(3) == ["96", "active", "126"])

        let exported = segments.map(SegmentExport.init)
        #expect(exported.map(\.durationClock) == [.elapsed, .active])
        #expect(exported.map(\.durationSeconds) == [126, 96])
    }

    // MARK: - CSV Escaping

    @Test func testCSVEscapingForQuotes() {
        let result = CSVRow.escape("say \"hello\"")
        #expect(result == "\"say \"\"hello\"\"\"")
    }

    @Test func testCSVEscapingForNewlines() {
        let result = CSVRow.escape("line1\nline2")
        #expect(result == "\"line1\nline2\"")
    }

    @Test func testCSVRowJoined() {
        let row = CSVRow.joined(["a", "b,c", "d"])
        #expect(row == "a,\"b,c\",d")
    }

    @Test func testCopiedTextHasTheValuesOfTheCSV() {
        let split = RunSplit(
            splitIndex: 1, elapsedSeconds: 300, paceSecondsPerKilometer: 300, startDistanceMeters: 0, endDistanceMeters: 1_000
        )
        let table = ExportService().splitsTable([split])
        #expect(table.tabSeparatedText + "\n" == table.csv.replacing(",", with: "\t"))
    }

    @Test func testCopiedRunsHavePlainValuesAndOneLineEach() {
        func entry(_ name: String, start: Date?, meters: Double, pace: Double, seconds: Double, device: String?, tags: [String]) -> WorkoutLibraryEntry {
            WorkoutLibraryEntry(
                id: UUID(), libraryIndex: 0, isFavorite: false, displayName: name, metadataName: nil, notes: nil,
                activityType: "running", deviceName: device, source: .fit, importProvider: nil, originalFilename: nil,
                startDate: start, totalDistanceMeters: meters, activePaceSecondsPerKilometer: pace,
                totalElapsedSeconds: seconds, hasHeartRate: false, hasCorrectedElevation: false,
                hasRecordedLaps: false, nameNotesRevision: "", tagNames: tags
            )
        }
        let table = ExportService().libraryRunsTable([
            entry("Long\trun\r\nhome", start: Date(timeIntervalSince1970: 0), meters: 10_020, pace: 330, seconds: 3_400, device: "Watch", tags: ["Race", "A\nB"]),
            entry("=SUM(A1)", start: nil, meters: 0, pace: 0, seconds: 0, device: nil, tags: []),
        ], timeZone: .gmt)
        #expect(table.tabSeparatedText.components(separatedBy: "\n") == [
            "Date\tName\tTags\tDistance_km\tActive_Pace_min_km\tElapsed_Duration_s\tSource\tDevice",
            "1970-01-01 00:00:00\tLong run home\tRace, A B\t10.02\t5.50\t3400\tFIT\tWatch",
            "\t'=SUM(A1)\t\t\t\t\tFIT\t",
        ])
    }

    @Test func testCSVMitigatesFormulaInjection() {
        // Valid numbers: no injection prefix (comma decimal gets standard CSV quoting only)
        #expect(CSVRow.escape("-30") == "-30")
        #expect(CSVRow.escape("-30.5") == "-30.5")
        #expect(CSVRow.escape("+42.0") == "+42.0")
        #expect(CSVRow.escape("-30,5") == "\"-30,5\"")

        // Potential formulas should be prefixed with single quote to force text interpretation
        #expect(CSVRow.escape("=cmd|' /C calc'!A0") == "'=cmd|' /C calc'!A0")
        #expect(CSVRow.escape("+cmd|' /C calc'!A0") == "'+cmd|' /C calc'!A0")
        #expect(CSVRow.escape("-cmd|' /C calc'!A0") == "'-cmd|' /C calc'!A0")
        #expect(CSVRow.escape("@SUM(A1:A2)") == "'@SUM(A1:A2)")

        // Leading whitespace is ignored for detection, but preserved in the exported value.
        #expect(CSVRow.escape(" =1+1") == "' =1+1")
        #expect(CSVRow.escape("  =Hill climb  ") == "'  =Hill climb  ")
        #expect(CSVRow.escape("\n=note") == "\"'\n=note\"")

        // Bare dangerous prefixes
        #expect(CSVRow.escape("=") == "'=")
        #expect(CSVRow.escape("+") == "'+")
        #expect(CSVRow.escape("-") == "'-")
        #expect(CSVRow.escape("@") == "'@")

        // @-prefixed numeric-like strings are treated as formulas (not numbers)
        #expect(CSVRow.escape("@42") == "'@42")

        // Empty string passes through unchanged
        #expect(CSVRow.escape("") == "")

        // Formula with embedded quotes
        #expect(CSVRow.escape("=SUM(\"A1\",\"B1\")") == "\"'=SUM(\"\"A1\"\",\"\"B1\"\")\"")

        // Tab-initiated formula (OWASP A1.4)
        #expect(CSVRow.escape("\t=SUM(A1:A2)") == "'\t=SUM(A1:A2)")

        // Vertical tab-initiated formula (OWASP A1.4)
        #expect(CSVRow.escape("\u{0B}=CMD('/c calc')") == "'\u{0B}=CMD('/c calc')")

        // Carriage return initiated formula (slow path via whitespace trimming)
        #expect(CSVRow.escape("\r=CMD('/c calc')") == "\"'\r=CMD('/c calc')\"")

        // Non-formula strings starting with whitespace must not be incorrectly escaped
        #expect(CSVRow.escape("\tHello") == "\tHello")
        #expect(CSVRow.escape("\rHello") == "\"\rHello\"")

        // Special case: Formula with comma that would also trigger normal CSV quoting
        #expect(CSVRow.escape("=cmd, /c calc") == "\"'=cmd, /c calc\"")
    }

    // MARK: - JSON Export

    @Test func testJSONSummaryContainsKeyFields() throws {
        let workout = createSampleWorkout()
        let segments = createSampleSegments()
        let result = try exportService.exportWorkoutSummaryJSON(workout: workout, segments: segments)

        let json = try JSONSerialization.jsonObject(with: result.data) as? [String: Any]
        #expect(json != nil)

        #expect((json?["appName"] as? String) == "RunPlay Studio")
        #expect(json?["exportVersion"] == nil)
        #expect(json?["privacyNote"] != nil)
        let note = json?["privacyNote"] as? String
        #expect(note?.contains("local") == true || note?.contains("Local") == true)
        #expect(json?["workoutTitle"] != nil)
        #expect((json?["elevationAnalysisAvailable"] as? Bool) == true)
        #expect(
            (json?["elevationAnalysis"] as? String) == "Distance-smoothed altitude with threshold-confirmed ascent and descent"
        )
        #expect(json?["qualityDiagnostics"] != nil)
        #expect(json?["totalDistanceMeters"] != nil)
    }

    @Test func testExportsUseCorrectedElevationAnalysisValues() throws {
        var points = createSamplePoints()
        let jitter = [-1.0, 0, 1, 0]
        for index in points.indices {
            points[index].altitudeMeters = 100 + jitter[index % jitter.count]
        }
        var workout = RunWorkout(routePoints: points)
        WorkoutAnalyzer().analyze(&workout)

        let result = try exportService.exportWorkoutSummaryJSON(
            workout: workout,
            segments: workout.segments
        )
        let json = try #require(
            JSONSerialization.jsonObject(with: result.data) as? [String: Any]
        )
        let csv = exportService.generateSplitsCSV(workout: workout)
        let card = ExportSummaryCardModel(workout: workout, segments: workout.segments)

        #expect((json["elevationGainMeters"] as? Double) == 0)
        #expect((json["elevationLossMeters"] as? Double) == 0)
        #expect((json["elevationAnalysisAvailable"] as? Bool) == true)
        #expect(!csv.lowercased().contains("nan"))
        #expect(card.elevationGainText.contains("0"))
        #expect(card.elevationLossText.contains("0"))
    }

    @Test func testUnavailableElevationIsExplicitInJSONAndPNGModel() throws {
        var points = createSamplePoints()
        for index in points.indices {
            points[index].altitudeMeters = nil
        }
        var workout = RunWorkout(routePoints: points)
        WorkoutAnalyzer().analyze(&workout)

        let result = try exportService.exportWorkoutSummaryJSON(workout: workout, segments: [])
        let json = try #require(
            JSONSerialization.jsonObject(with: result.data) as? [String: Any]
        )
        let card = ExportSummaryCardModel(workout: workout, segments: [])

        #expect((json["elevationAnalysisAvailable"] as? Bool) == false)
        #expect(card.elevationGainText == "N/A")
        #expect(card.elevationLossText == "N/A")
    }

    @Test func testPausedWorkoutExportsExplicitSummaryAndSplitClocks() throws {
        let workout = createPausedWorkout()
        let result = try exportService.exportWorkoutSummaryJSON(workout: workout, segments: [])
        let json = try #require(
            JSONSerialization.jsonObject(with: result.data) as? [String: Any]
        )

        #expect((json["totalElapsedSeconds"] as? Double) == 3_300)
        #expect((json["totalActiveSeconds"] as? Double) == 300)
        #expect((json["totalPausedSeconds"] as? Double) == 3_000)
        #expect((json["activePaceSecondsPerKilometer"] as? Double) == 300)
        #expect((json["elapsedPaceSecondsPerKilometer"] as? Double) == 3_300)

        let splits = try #require(json["splits"] as? [[String: Any]])
        let first = try #require(splits.first)
        #expect((first["elapsedDurationSeconds"] as? Double) == 3_300)
        #expect((first["activeDurationSeconds"] as? Double) == 300)

        let csv = exportService.generateSplitsCSV(workout: workout)
        let rows = csv.split(separator: "\n").map(String.init)
        #expect(rows.count == 2)
        #expect(rows[1].contains("3300,300,300,0,5,5,55"))

        let card = ExportSummaryCardModel(workout: workout, segments: [])
        #expect(card.elapsedTimeText == "55:00")
        #expect(card.activeTimeText == "05:00")
        #expect(card.pausedTimeText == "50:00")
        #expect(card.activePaceText != card.elapsedPaceText)
    }

    @Test func testJSONSummaryContainsSegments() throws {
        let workout = createSampleWorkout()
        let segments = createSampleSegments()
        let result = try exportService.exportWorkoutSummaryJSON(workout: workout, segments: segments)

        let json = try JSONSerialization.jsonObject(with: result.data) as? [String: Any]
        let segs = json?["segments"] as? [[String: Any]]
        #expect(segs != nil)
        #expect(segs!.count == segments.count)
        #expect((segs?.first { $0["type"] as? String == "biggestClimb" }?["elevationMetric"] as? String) == "corrected_ascent")
        #expect((segs?.first { $0["type"] as? String == "biggestDescent" }?["elevationMetric"] as? String) == "corrected_descent")
        #expect(
            (segs?.first { $0["type"] as? String == "biggestDescent" }?["correctedElevationValueMeters"] as? Double) == 30
        )
    }

    // MARK: - Filename Builder

    @Test func testFilenameBuilderForCSV() {
        let filename = ExportFilenameBuilder.filename(for: nil, format: .splitsCSV)
        #expect(filename.hasSuffix(".csv"))
        #expect(filename.contains("runplay"))
    }

    @Test func testEveryExportOfARunIsNamedAfterIt() throws {
        let workout = createSampleWorkout()
        let segments = createSampleSegments()
        let splits = try exportService.exportSplitsCSV(workout: workout).filename
        let segmentFile = try exportService.exportSegmentsCSV(workout: workout, segments: segments).filename
        // No comparison with a second generated name: its timestamp can be a
        // second later.
        #expect(splits.hasPrefix("test-run-"))
        #expect(segmentFile.hasPrefix("test-run-segments-"))
        #expect(segmentFile.hasSuffix(".csv"))
    }

    // MARK: - Edge Cases

    @Test func testEmptySplitsDoesNotCrash() {
        let workout = RunWorkout(routePoints: createSamplePoints())
        let csv = exportService.generateSplitsCSV(workout: workout)
        #expect(csv.contains("Split")) // Header only
    }

    @Test func testEmptySegmentsDoesNotCrash() {
        let csv = exportService.generateSegmentsCSV(segments: [])
        #expect(csv.contains("Type")) // Header only
    }

    // MARK: - Non-finite Export Safety

    @Test func testExportSplitsCSVWithNonFiniteValuesDoesNotContainNaN() {
        var split = RunSplit(
            splitIndex: 1,
            elapsedSeconds: 300,
            paceSecondsPerKilometer: 300,
            startDistanceMeters: 0,
            endDistanceMeters: 1_000
        )
        split.elapsedSeconds = .nan
        split.activeSeconds = .infinity
        split.paceSecondsPerKilometer = .nan
        split.elapsedPaceSecondsPerKilometer = .infinity
        split.elevationGainMeters = .nan
        split.averageHeartRateBPM = .infinity
        let workout = RunWorkout(splits: [split])
        let csv = exportService.generateSplitsCSV(workout: workout)
        let rows = csv.split(separator: "\n").map(String.init)
        let fields = rows[1].split(separator: ",", omittingEmptySubsequences: false)

        #expect(fields.count == 14)
        // NaN/inf fields are at indices 4,5,9,10,11,12.
        // Fields 6...8 retain their initial moving values; 13 is empty power.
        let nanFields: Set<Int> = [4, 5, 9, 10, 11, 12]
        for idx in nanFields where idx < fields.count {
            #expect(fields[idx].isEmpty, "Field \(idx) should be empty but was '\(fields[idx])'")
        }
        #expect(fields[6] == "300")
        #expect(fields[7] == "0")
        #expect(fields[8] == "5")
        #expect(!csv.lowercased().contains("nan"))
        #expect(!csv.lowercased().contains("inf"))
    }

    @Test func testJSONSummarySanitizesNonFiniteMetrics() throws {
        var workout = createSampleWorkout()
        workout.summary.totalElapsedSeconds = .nan
        workout.summary.totalActiveSeconds = .infinity
        workout.summary.totalPausedSeconds = -.infinity
        workout.summary.averagePaceSecondsPerKilometer = .nan
        workout.summary.elapsedPaceSecondsPerKilometer = .infinity

        let result = try exportService.exportWorkoutSummaryJSON(workout: workout, segments: [])
        let json = try #require(
            JSONSerialization.jsonObject(with: result.data) as? [String: Any]
        )

        #expect((json["totalElapsedSeconds"] as? Double) == 0)
        #expect((json["totalActiveSeconds"] as? Double) == 0)
        #expect((json["totalPausedSeconds"] as? Double) == 0)
        #expect((json["activePaceSecondsPerKilometer"] as? Double) == 0)
        #expect((json["elapsedPaceSecondsPerKilometer"] as? Double) == 0)
    }

    @Test func testExportSegmentsCSVWithNonFinitePaceDoesNotCrash() {
        let segment = SegmentHighlight(
            type: .fastest1km,
            title: "Test",
            subtitle: "Test",
            startDistanceMeters: 0,
            endDistanceMeters: 1000,
            startElapsedSeconds: 0,
            endElapsedSeconds: 300,
            durationSeconds: 300,
            distanceMeters: 1000,
            paceSecondsPerKilometer: .nan,
            sourcePointRange: 0..<10
        )

        let csv = exportService.generateSegmentsCSV(segments: [segment])
        #expect(!csv.contains("nan"), "CSV should not contain 'nan'")
    }

    // MARK: - Summary card model

    @Test func testSummaryCardModelBuildsFromWorkout() {
        let workout = createSampleWorkout()
        let segments = createSampleSegments()
        let model = ExportSummaryCardModel(workout: workout, segments: segments)

        #expect(model.appBranding == "RunPlay Studio")
        #expect(!model.workoutTitle.isEmpty)
        #expect(!model.dateText.isEmpty)
        #expect(model.distanceText.contains("km"))
        #expect(model.durationText.contains(":"))
        #expect(model.paceText.contains("/km"))
        #expect(model.elevationGainText.contains("m"))
        #expect(!model.segments.isEmpty)
        #expect(!model.splits.isEmpty)
        #expect(model.privacyNote.contains("RunPlay Studio"))
        #expect(model.privacyNote.contains("local") || model.privacyNote.contains("Local"))
    }

    @Test func testSummaryCardModelHandlesMissingHeartRate() {
        let points = (0..<10).map { i in
            RoutePoint(
                timestamp: Date(),
                latitude: 37.7749,
                longitude: -122.4194,
                altitudeMeters: 10,
                distanceFromStartMeters: Double(i) * 100,
                elapsedSeconds: Double(i) * 30
            )
        }
        let workout = RunWorkout(routePoints: points)
        let model = ExportSummaryCardModel(workout: workout, segments: [])

        #expect(model.heartRateText == nil)
        #expect(model.maxHeartRateText == nil)
        #expect(!model.distanceText.isEmpty)
    }

    @Test func testSummaryCardModelHandlesEmptySegments() {
        let workout = createSampleWorkout()
        let model = ExportSummaryCardModel(workout: workout, segments: [])

        #expect(model.segments.isEmpty)
        #expect(!model.splits.isEmpty)
    }

    @Test func testSummaryCardMapInclusiveLayoutUsesCompactLimits() {
        let splits = (1...12).map { (index: Int) -> RunSplit in
            RunSplit(
                splitIndex: index,
                elapsedSeconds: 300,
                paceSecondsPerKilometer: 300,
                startDistanceMeters: Double(index - 1) * 1_000,
                endDistanceMeters: Double(index) * 1_000
            )
        }
        let workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Many Splits", activityType: "run"),
            source: .json,
            routePoints: createSamplePoints(),
            splits: splits,
            summary: RunSummary(totalDistanceMeters: 12_000, totalElapsedSeconds: 3_600)
        )
        let segments = (0..<8).map { (index: Int) -> SegmentHighlight in
            SegmentHighlight(
                type: .fastest1km,
                title: "Segment \(index + 1)",
                subtitle: "value",
                startDistanceMeters: Double(index) * 100,
                endDistanceMeters: Double(index + 1) * 100,
                startElapsedSeconds: Double(index) * 30,
                endElapsedSeconds: Double(index + 1) * 30,
                durationSeconds: 30,
                distanceMeters: 100,
                paceSecondsPerKilometer: 300,
                sourcePointRange: 0..<2
            )
        }

        let metrics = ExportSummaryCardModel(workout: workout, segments: segments, layout: .metricsOnly)
        let mapCard = ExportSummaryCardModel(
            workout: workout,
            segments: segments,
            layout: .mapInclusive,
            includesMapImagery: true
        )

        #expect(metrics.segments.count == 5)
        #expect(metrics.splits.count == 10)
        #expect(mapCard.segments.count == 3)
        #expect(mapCard.splits.count == 5)
        #expect(mapCard.segmentsTruncationText != nil)
        #expect(mapCard.splitsTruncationText != nil)
        #expect(mapCard.privacyNote.contains("Apple Maps"))
        #expect(!metrics.privacyNote.contains("Apple Maps"))
    }

    @Test func testFilenameBuilderHandlesDemoExportNames() {
        let workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Morning Park Demo / Export: Test", activityType: "running"),
            source: .json,
            routePoints: createSamplePoints()
        )

        let filename = ExportFilenameBuilder.filename(for: workout, format: .json)

        #expect(filename.hasPrefix("morning-park-demo-export-test"))
        #expect(filename.hasSuffix(".json"))
        #expect(!filename.contains("/"))
        #expect(!filename.contains(":"))
        #expect(!filename.contains(" "))
        #expect(filename.count <= 80) // Reasonable length
    }

    // MARK: - Helpers

    private func createSampleWorkout() -> RunWorkout {
        var points: [RoutePoint] = []
        let startDate = Date()

        for i in 0..<100 {
            let dist = Double(i) * 50
            let time = Double(i) * 15
            points.append(RoutePoint(
                timestamp: startDate.addingTimeInterval(time),
                latitude: 37.7749 + dist / 111000,
                longitude: -122.4194,
                altitudeMeters: 10 + Double(i) * 0.5,
                distanceFromStartMeters: dist,
                elapsedSeconds: time,
                heartRateBPM: 120 + Double(i % 20)
            ))
        }

        var workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Test Run", activityType: "running", startDate: startDate),
            source: .json,
            routePoints: points
        )

        let analyzer = WorkoutAnalyzer()
        analyzer.analyze(&workout)
        return workout
    }

    private func createSamplePoints() -> [RoutePoint] {
        (0..<10).map { i in
            RoutePoint(
                timestamp: Date(),
                latitude: 37.7749,
                longitude: -122.4194,
                altitudeMeters: 10,
                distanceFromStartMeters: Double(i) * 100,
                elapsedSeconds: Double(i) * 30
            )
        }
    }

    private func createRecordedLapWorkout() -> RunWorkout {
        var workout = createSampleWorkout()
        workout.recordedLaps = [RecordedLap(
            lapIndex: 1,
            source: .tcx,
            trigger: .unknownTCX("=SUM(A1:A2)"),
            startElapsedSeconds: 0,
            endElapsedSeconds: 300,
            startDistanceMeters: 0,
            endDistanceMeters: 1_000,
            elapsedSeconds: 300,
            activeSeconds: 280,
            movingSeconds: 260,
            averageHeartRateBPM: 145,
            maximumHeartRateBPM: 160,
            averageCadence: 180,
            elevationGainMeters: 12,
            elevationLossMeters: 4,
            reportedMetrics: RecordedLapReportedMetrics(
                elapsedSeconds: 301,
                timerSeconds: 280,
                distanceMeters: 1_005,
                rawIntensityValue: "Active",
                rawTriggerValue: "=SUM(A1:A2)"
            )
        )]
        workout.recordedLapDiagnostics = RecordedLapDiagnostics(
            sourceLapCount: 1,
            importedLapCount: 1,
            triggersAvailable: true
        )
        return workout
    }

    private func createPausedWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [
            RoutePoint(timestamp: start, latitude: 1, longitude: 1, distanceFromStartMeters: 0, elapsedSeconds: 0, routeSegmentIndex: 0),
            RoutePoint(timestamp: start.addingTimeInterval(180), latitude: 1.006, longitude: 1, distanceFromStartMeters: 600, elapsedSeconds: 180, routeSegmentIndex: 0),
            RoutePoint(timestamp: start.addingTimeInterval(3_180), latitude: 1.006, longitude: 1, distanceFromStartMeters: 600, elapsedSeconds: 3_180, routeSegmentIndex: 1),
            RoutePoint(timestamp: start.addingTimeInterval(3_300), latitude: 1.01, longitude: 1, distanceFromStartMeters: 1_000, elapsedSeconds: 3_300, routeSegmentIndex: 1)
        ]
        var workout = RunWorkout(routePoints: points)
        WorkoutAnalyzer().analyze(&workout)
        return workout
    }

    private func createSampleSegments() -> [SegmentHighlight] {
        [
            SegmentHighlight(type: .fastest400m, title: "Fastest 400m", subtitle: "4:00 /km", startDistanceMeters: 0, endDistanceMeters: 400, startElapsedSeconds: 0, endElapsedSeconds: 96, durationSeconds: 96, distanceMeters: 400, paceSecondsPerKilometer: 240, sourcePointRange: 0..<10, displayPriority: 1),
            SegmentHighlight(type: .fastest1km, title: "Fastest Kilometer", subtitle: "4:15 /km", startDistanceMeters: 0, endDistanceMeters: 1000, startElapsedSeconds: 0, endElapsedSeconds: 255, durationSeconds: 255, distanceMeters: 1000, paceSecondsPerKilometer: 255, sourcePointRange: 0..<20, displayPriority: 2),
            SegmentHighlight(type: .slowest1km, title: "Slowest Kilometer", subtitle: "6:00 /km", startDistanceMeters: 2000, endDistanceMeters: 3000, startElapsedSeconds: 600, endElapsedSeconds: 960, durationSeconds: 360, distanceMeters: 1000, paceSecondsPerKilometer: 360, sourcePointRange: 40..<60, displayPriority: 3),
            SegmentHighlight(type: .biggestClimb, title: "Biggest Climb", subtitle: "+50 m ↑", startDistanceMeters: 1000, endDistanceMeters: 2000, startElapsedSeconds: 255, endElapsedSeconds: 600, durationSeconds: 345, distanceMeters: 1000, elevationDeltaMeters: 50, sourcePointRange: 20..<40, displayPriority: 4),
            SegmentHighlight(type: .biggestDescent, title: "Biggest Descent", subtitle: "-30 m ↓", startDistanceMeters: 3000, endDistanceMeters: 4000, startElapsedSeconds: 960, endElapsedSeconds: 1260, durationSeconds: 300, distanceMeters: 1000, elevationDeltaMeters: -30, sourcePointRange: 60..<80, displayPriority: 5)
        ]
    }
}
