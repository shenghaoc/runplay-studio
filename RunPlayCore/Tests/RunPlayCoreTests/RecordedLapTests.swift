import Foundation
import Testing
@testable import RunPlayCore

@Suite struct RecordedLapTests {

    @Test func testEmptyCollectionOnNewWorkout() {
        let workout = RunWorkout()
        #expect(workout.recordedLaps.isEmpty)
    }

    @Test func testOneLapRoundTrip() throws {
        let lap = RecordedLap(
            lapIndex: 1,
            source: .fit,
            trigger: .manual,
            sourceStartDate: Date(timeIntervalSince1970: 1_000),
            sourceEndDate: Date(timeIntervalSince1970: 1_300),
            startElapsedSeconds: 0,
            endElapsedSeconds: 300,
            startDistanceMeters: 0,
            endDistanceMeters: 1_000,
            elapsedSeconds: 300,
            activeSeconds: 280,
            movingSeconds: 260,
            activePaceSecondsPerKilometer: 280,
            movingPaceSecondsPerKilometer: 260,
            elapsedPaceSecondsPerKilometer: 300,
            averageHeartRateBPM: 150,
            maximumHeartRateBPM: 165,
            averageCadence: 88,
            elevationGainMeters: 12,
            elevationLossMeters: 5,
            reportedMetrics: RecordedLapReportedMetrics(
                elapsedSeconds: 301,
                timerSeconds: 279,
                distanceMeters: 1_005,
                rawIntensityValue: "Active",
                rawTriggerValue: "0"
            )
        )

        let workout = RunWorkout(source: .fit, recordedLaps: [lap])

        let data = try JSONEncoder().encode(workout)
        let decoded = try JSONDecoder().decode(RunWorkout.self, from: data)

        #expect(decoded.recordedLaps.count == 1)
        let d = decoded.recordedLaps[0]
        #expect(d.lapIndex == 1)
        #expect(d.trigger == .manual)
        #expect(abs(d.distanceMeters - 1_000) <= 0.001)
        #expect(abs(d.elapsedSeconds - 300) <= 0.001)
        #expect(abs(d.activeSeconds - 280) <= 0.001)
        #expect(abs(d.movingSeconds - 260) <= 0.001)
        #expect(abs(d.stoppedSeconds - 20) <= 0.001)
        #expect(abs(d.pausedSeconds - 20) <= 0.001)
        #expect(abs((d.reportedMetrics?.distanceMeters ?? -1) - 1_005) <= 0.001)
        #expect(d.reportedMetrics?.rawIntensityValue == "Active")
        #expect(d.reportedMetrics?.rawTriggerValue == "0")
    }

    @Test func testUnknownTriggerRoundTrip() throws {
        let fitUnknown = RecordedLapTrigger.unknownFIT(42)
        let tcxUnknown = RecordedLapTrigger.unknownTCX("HeartRate")

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let fitData = try encoder.encode(fitUnknown)
        #expect(try decoder.decode(RecordedLapTrigger.self, from: fitData) == fitUnknown)

        let tcxData = try encoder.encode(tcxUnknown)
        #expect(try decoder.decode(RecordedLapTrigger.self, from: tcxData) == tcxUnknown)
    }

    @Test func testUnknownFITTriggerDisplayNamePromotesByteCodeForFormatting() {
        #expect(
            RecordedLapTrigger.unknownFIT(.max).displayName == "Unknown (FIT 255)"
        )
    }


    @Test func testInvariantEnforcement() {
        let lap = RecordedLap(
            lapIndex: 1,
            startDistanceMeters: 100,
            endDistanceMeters: 50, // less than start
            elapsedSeconds: 100,
            activeSeconds: 150, // exceeds elapsed
            movingSeconds: 200 // exceeds active
        )
        #expect(abs(lap.activeSeconds - 100) <= 0.001)
        #expect(abs(lap.movingSeconds - 100) <= 0.001)
        #expect(abs(lap.stoppedSeconds - 0) <= 0.001)
        #expect(abs(lap.pausedSeconds - 0) <= 0.001)
        #expect(abs(lap.endDistanceMeters - 100) <= 0.001)
        #expect(abs(lap.distanceMeters - 0) <= 0.001)
    }

    @Test func testExplicitZeroClocksRemainValid() {
        let fullyPaused = RecordedLap(
            lapIndex: 1,
            elapsedSeconds: 30,
            activeSeconds: 0,
            movingSeconds: 0
        )
        #expect(abs(fullyPaused.activeSeconds - 0) <= 0.001)
        #expect(abs(fullyPaused.pausedSeconds - 30) <= 0.001)

        let fullyStopped = RecordedLap(
            lapIndex: 2,
            elapsedSeconds: 30,
            activeSeconds: 30,
            movingSeconds: 0
        )
        #expect(abs(fullyStopped.movingSeconds - 0) <= 0.001)
        #expect(abs(fullyStopped.stoppedSeconds - 30) <= 0.001)
    }

    @Test func testNonFiniteValuesSanitised() {
        let lap = RecordedLap(
            lapIndex: 1,
            startElapsedSeconds: .nan,
            endElapsedSeconds: .infinity,
            endDistanceMeters: .nan,
            elapsedSeconds: -.infinity,
            averageHeartRateBPM: .nan
        )
        #expect(lap.startElapsedSeconds == 0)
        #expect(lap.distanceMeters == 0)
        #expect(lap.elapsedSeconds == 0)
        #expect(lap.averageHeartRateBPM == nil)
    }

    @Test func testInvalidOptionalMetricsAreUnavailableInsteadOfNegativeOrImplausible() {
        let reported = RecordedLapReportedMetrics(
            elapsedSeconds: -1,
            timerSeconds: -2,
            distanceMeters: -3,
            ascentMeters: -4,
            descentMeters: -5,
            averageHeartRateBPM: 500,
            maximumHeartRateBPM: 0,
            averageCadence: 301,
            averageSpeedMetersPerSecond: -6,
            maximumSpeedMetersPerSecond: -7,
            calories: -8,
            rawIntensityValue: "  ",
            rawTriggerValue: "  "
        )
        #expect(reported.isEmpty)

        let lap = RecordedLap(
            lapIndex: 1,
            averageHeartRateBPM: 500,
            maximumHeartRateBPM: -1,
            averageCadence: 301,
            elevationGainMeters: -2,
            elevationLossMeters: -3,
            reportedMetrics: reported
        )
        #expect(lap.averageHeartRateBPM == nil)
        #expect(lap.maximumHeartRateBPM == nil)
        #expect(lap.averageCadence == nil)
        #expect(lap.elevationGainMeters == nil)
        #expect(lap.elevationLossMeters == nil)
        #expect(lap.reportedMetrics == nil)
    }

    @Test func testDecodedWorkoutReappliesRecordedLapInvariants() throws {
        var workout = RunWorkout(
            recordedLaps: [RecordedLap(
                lapIndex: 1,
                startElapsedSeconds: 10,
                endElapsedSeconds: 20,
                startDistanceMeters: 100,
                endDistanceMeters: 200,
                elapsedSeconds: 10,
                activeSeconds: 8,
                movingSeconds: 7,
                averageHeartRateBPM: 150,
                averageCadence: 180,
                elevationGainMeters: 5,
                reportedMetrics: RecordedLapReportedMetrics(distanceMeters: 1_000)
            )]
        )
        workout.recordedLaps[0].activeSeconds = 30
        workout.recordedLaps[0].movingSeconds = 40
        workout.recordedLaps[0].lapIndex = 0
        workout.recordedLaps[0].averageHeartRateBPM = -1
        workout.recordedLaps[0].averageCadence = -1
        workout.recordedLaps[0].elevationGainMeters = -1
        workout.recordedLaps[0].reportedMetrics?.distanceMeters = -1_000
        workout.recordedLaps[0].reportedMetrics?.averageHeartRateBPM = 999

        let encoded = try JSONEncoder().encode(workout)
        let decoded = try JSONDecoder().decode(RunWorkout.self, from: encoded)
        let sanitized = try #require(decoded.recordedLaps.first)

        #expect(abs(sanitized.activeSeconds - 10) <= 0.001)
        #expect(abs(sanitized.movingSeconds - 10) <= 0.001)
        #expect(sanitized.lapIndex == 1)
        #expect(sanitized.averageHeartRateBPM == nil)
        #expect(sanitized.averageCadence == nil)
        #expect(sanitized.elevationGainMeters == nil)
        #expect(sanitized.reportedMetrics == nil)
    }

    @Test func testReanalysisClearsStaleDiagnosticsWhenLapsAreAbsent() {
        var workout = RunWorkout()
        workout.recordedLapDiagnostics = RecordedLapDiagnostics(
            sourceLapCount: 2,
            importedLapCount: 1,
            malformedLapCount: 1
        )

        WorkoutAnalyzer().analyze(&workout)

        #expect(workout.recordedLapDiagnostics == .empty)
    }

    @Test func testStableIDsThroughReanalysis() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for i in 0..<11 {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(Double(i) * 60),
                latitude: 37.7 + Double(i) * 0.001,
                longitude: -122.4,
                distanceFromStartMeters: Double(i) * 100,
                elapsedSeconds: Double(i) * 60
            ))
        }

        let id = UUID()
        let provisional = RecordedLap.provisional(
            id: id,
            lapIndex: 1,
            source: .tcx,
            trigger: .manual,
            sourceStartDate: start,
            sourceEndDate: start.addingTimeInterval(300),
            reportedMetrics: nil
        )

        var workout = RunWorkout(source: .tcx, routePoints: points, recordedLaps: [provisional])
        WorkoutAnalyzer().analyze(&workout)

        #expect(workout.recordedLaps.count == 1)
        #expect(workout.recordedLaps[0].id == id)
        #expect(workout.recordedLaps[0].distanceMeters > 0)

        let preservedID = workout.recordedLaps[0].id
        WorkoutAnalyzer().analyze(&workout)
        #expect(workout.recordedLaps[0].id == preservedID)
    }

    @Test func testFITTriggerMapping() {
        #expect(RecordedLapTrigger.fromFITLapTrigger(0) == .manual)
        #expect(RecordedLapTrigger.fromFITLapTrigger(1) == .time)
        #expect(RecordedLapTrigger.fromFITLapTrigger(2) == .distance)
        #expect(RecordedLapTrigger.fromFITLapTrigger(3) == .position)
        #expect(RecordedLapTrigger.fromFITLapTrigger(7) == .sessionEnd)
        #expect(RecordedLapTrigger.fromFITLapTrigger(8) == .fitnessEquipment)
        #expect(RecordedLapTrigger.fromFITLapTrigger(99) == .unknownFIT(99))
        #expect(RecordedLapTrigger.fromFITLapTrigger(nil) == .unavailable)
        #expect(RecordedLapTrigger.fromFITLapTrigger(0xFF) == .unavailable)
    }

    @Test func testTCXTriggerMapping() {
        #expect(RecordedLapTrigger.fromTCXTriggerMethod("Manual") == .manual)
        #expect(RecordedLapTrigger.fromTCXTriggerMethod("Distance") == .distance)
        #expect(RecordedLapTrigger.fromTCXTriggerMethod("Time") == .time)
        #expect(RecordedLapTrigger.fromTCXTriggerMethod("Location") == .position)
        #expect(RecordedLapTrigger.fromTCXTriggerMethod("HeartRate") == .unknownTCX("HeartRate"))
        #expect(RecordedLapTrigger.fromTCXTriggerMethod(nil) == .unavailable)
    }
}
