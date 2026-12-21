import AppKit
import SwiftUI
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The distance chart's x axis belongs to the workout, not to the replay
/// position. An automatic domain widened to fit the position's label, so the
/// axis ran to negative kilometres when replay started and moved on every tick.
@MainActor
@Suite struct MetricsChartAxisTests {
    @Test func testTheReplayPositionDoesNotMoveTheXAxis() throws {
        let start = try #require(try leftmostSeriesColumn(currentDistance: 0), "no series was drawn")
        for distance in [100.0, 20_000, 39_800] {
            let column = try #require(try leftmostSeriesColumn(currentDistance: distance), "no series was drawn")
            #expect(abs(column - start) <= 2, "the series moved at \(distance) m")
        }
    }

    @Test func testTheXDomainIsTheWholeWorkout() {
        #expect(MetricChartXDomain.kilometers(totalDistanceMeters: 41_970) == (0...41.97))
        #expect(MetricChartXDomain.kilometers(totalDistanceMeters: 0) == (0...0.001))
        #expect(MetricChartXDomain.kilometers(totalDistanceMeters: .nan) == (0...0.001))
    }

    @Test func testTheCursorLabelStaysInsideThePlot() {
        func leading(_ ruleX: CGFloat) -> CGFloat {
            MetricChartCursor.labelLeading(ruleX: ruleX, labelWidth: 40, plotWidth: 500)
        }
        #expect(leading(0) == 0)
        #expect(leading(250) == 230)
        #expect(leading(500) == 460)
        #expect(MetricChartCursor.labelLeading(ruleX: 5, labelWidth: 40, plotWidth: 20) == 0)
    }

    // MARK: - Rendering

    /// 40 km of rolling elevation.
    private var routePoints: [RoutePoint] {
        (0...200).map { index in
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: Double(index)),
                latitude: 46.44,
                longitude: 7.3,
                altitudeMeters: 400 + 30 * sin(Double(index) / 15),
                distanceFromStartMeters: Double(index) * 200
            )
        }
    }

    /// The first pixel column holding the elevation series' colour: where the
    /// plotted line starts.
    private func leftmostSeriesColumn(currentDistance: Double) throws -> Int? {
        let points = routePoints
        let view = MetricsChartView(
            routePoints: points,
            timeline: WorkoutTimeline(routePoints: points),
            currentDistance: currentDistance
        )
        .frame(width: 800, height: 400)
        .environment(\.colorScheme, .light)

        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        defer { window.contentView = nil }
        // The chart builds its data in `onAppear`.
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        }

        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return (0..<bitmap.pixelsWide).first { column in
            (0..<bitmap.pixelsHigh).contains { row in
                guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { return false }
                return color.greenComponent - color.redComponent > 0.25
                    && color.greenComponent - color.blueComponent > 0.15
            }
        }
    }
}
