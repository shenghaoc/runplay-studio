import AppKit
import Foundation
import RunPlayCore
import SwiftUI
import Testing
@testable import RunPlayStudio

/// The chart shows replay's value at every route point, also where several
/// points share one distance.
@MainActor
@Suite struct MetricChartReplayValueTests {
    private typealias Fixtures = HeartRateDisplayFixtures

    /// A runner who slows down, stands still at 100 m, pauses the recording
    /// there and runs on. Speed, power and altitude differ at each point.
    private func routePoints(withHeartRate: Bool) -> [RoutePoint] {
        let positions: [(seconds: Double, metres: Double, speed: Double, segment: Int)] = [
            (0, 0, 4, 0), (20, 80, 4, 0), (30, 100, 2, 0), (40, 100, 1, 0), (50, 100, 0.5, 0), (60, 100, 0.4, 0),
            (300, 100, 3, 1), (320, 160, 3, 1), (340, 220, 3, 1),
        ]
        return positions.enumerated().map { index, position in
            let step = Double(index)
            return RoutePoint(
                timestamp: Fixtures.start.addingTimeInterval(position.seconds),
                latitude: 1 + position.metres / 111_000,
                longitude: 103,
                altitudeMeters: 20.6 + step,
                distanceFromStartMeters: position.metres,
                elapsedSeconds: position.seconds,
                speedMetersPerSecond: position.speed,
                heartRateBPM: withHeartRate ? 120.6 + step : nil,
                powerWatts: 200.6 + step,
                routeSegmentIndex: position.segment
            )
        }
    }

    @Test(arguments: [true, false])
    func theChartShowsReplaysValueAtEveryPoint(heartRateOnRoute: Bool) throws {
        let points = routePoints(withHeartRate: heartRateOnRoute)
        let workout = Fixtures.workout(
            source: heartRateOnRoute ? .fit : .healthKit,
            routePoints: points,
            series: heartRateOnRoute ? nil : Fixtures.series(
                points.enumerated().map { ($1.elapsedSeconds, 120.6 + Double($0)) }
            )
        )
        let context = WorkoutAnalysisContext(workout: workout)
        let controller = ReplayController()
        controller.load(workout)

        var paces: Set<Double> = []
        for index in workout.routePoints.indices {
            let replay = controller.selectedMetrics
            try #require(controller.state.currentPointIndex == index)
            let chart = MetricsChartView(
                routePoints: workout.routePoints,
                elevationProfile: context.elevationProfile,
                smoothedSpeed: context.smoothedSpeed,
                summary: workout.summary,
                currentMetrics: replay,
                heartRate: .plan(for: workout)
            )

            let expected: [(MetricsChartView.MetricType, value: Double?, text: String)] = [
                (.pace, replay.paceSecondsPerKilometer, replay.formattedPace),
                (.speed, replay.speedMetersPerSecond, replay.formattedSpeed),
                (.heartRate, replay.heartRateBPM, replay.formattedHeartRate),
                (.power, replay.powerWatts, replay.formattedPower),
                (.elevation, replay.altitudeMeters, replay.formattedElevation),
            ]
            for (metric, value, text) in expected {
                #expect(value != nil, "replay has no \(metric) at point \(index)")
                #expect(chart.currentValue(of: metric) == value, "\(metric) at point \(index)")
                #expect(chart.currentValueText(of: metric) == text, "\(metric) at point \(index)")
            }

            // Replay's values are this point's own.
            #expect(replay.speedMetersPerSecond == context.smoothedSpeed.speeds[index])
            #expect(replay.heartRateBPM == 120.6 + Double(index))
            #expect(replay.powerWatts == 200.6 + Double(index))
            if replay.distanceMeters == 100 { paces.formUnion([replay.paceSecondsPerKilometer].compactMap(\.self)) }
            controller.stepForward()
        }
        #expect(paces.count > 2, "the points at 100 m need different paces")
    }

    /// A reading outside the valid range is no value, in replay and in the
    /// chart, and no earlier reading takes its place.
    @Test(arguments: [true, false])
    func anInvalidHeartRateReadingIsNoValue(heartRateOnRoute: Bool) throws {
        let readings: [Double] = [120, 300, 140]
        let workout = Fixtures.workout(
            source: heartRateOnRoute ? .fit : .healthKit,
            routePoints: Fixtures.routePoints(count: 3, heartRate: heartRateOnRoute ? { readings[$0] } : nil),
            series: heartRateOnRoute ? nil : Fixtures.series(readings.enumerated().map { (Double($0) * 30, $1) })
        )
        let context = WorkoutAnalysisContext(workout: workout)
        let controller = ReplayController()
        controller.load(workout)

        var replayValues: [Double?] = []
        var chartValues: [Double?] = []
        var chartTexts: [String] = []
        for index in workout.routePoints.indices {
            try #require(controller.state.currentPointIndex == index)
            let chart = MetricsChartView(
                routePoints: workout.routePoints,
                elevationProfile: context.elevationProfile,
                smoothedSpeed: context.smoothedSpeed,
                summary: workout.summary,
                currentMetrics: controller.selectedMetrics,
                heartRate: .plan(for: workout)
            )
            replayValues.append(controller.selectedMetrics.heartRateBPM)
            chartValues.append(chart.currentValue(of: .heartRate))
            chartTexts.append(chart.currentValueText(of: .heartRate))
            controller.stepForward()
        }

        #expect(replayValues == [120, nil, 140])
        #expect(chartValues == [120, nil, 140])
        #expect(chartTexts == ["120 bpm", "No HR data", "140 bpm"])
    }

    @Test func aMissingValueIsNamed() {
        let context = WorkoutAnalysisContext(workout: RunWorkout())
        let chart = MetricsChartView(
            routePoints: [], smoothedSpeed: context.smoothedSpeed, summary: RunSummary()
        )
        #expect(chart.currentValue(of: .power) == nil)
        #expect(chart.currentValueText(of: .power) == "No power data")
    }

    /// The value appears when the replay starts, and its width changes.
    @Test(arguments: [700.0, 1_200.0])
    func theValueDoesNotMoveTheZoomButtons(width: Double) throws {
        let workout = Fixtures.workout(routePoints: routePoints(withHeartRate: false))
        let context = WorkoutAnalysisContext(workout: workout)
        func controlFrames(at metrics: SelectedMetrics) -> [CGRect] {
            let view = NSHostingView(rootView: MetricsChartView(
                routePoints: workout.routePoints, smoothedSpeed: context.smoothedSpeed,
                summary: workout.summary, currentMetrics: metrics
            ))
            // The chart gets its data when it appears, which needs a window.
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: width, height: 400),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: .now + 0.1)
            view.layoutSubtreeIfNeeded()
            func controls(in parent: NSView) -> [NSView] {
                parent.subviews.flatMap { ($0 is NSSegmentedControl ? [$0] : []) + controls(in: $0) }
            }
            return controls(in: view).map { $0.convert($0.bounds, to: view) }
        }
        let atStart = controlFrames(at: SelectedMetrics())
        try #require(atStart.count == 2, "the metric picker and the zoom buttons")
        for altitude in [5, 1_234.5, nil] {
            #expect(controlFrames(at: SelectedMetrics(distanceMeters: 50, altitudeMeters: altitude)) == atStart)
        }
    }
}
