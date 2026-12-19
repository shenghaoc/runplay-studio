import AppKit
import SwiftUI
import XCTest
import RunPlayCore
@testable import RunPlayStudio

/// The distance chart's x axis belongs to the workout, not to the replay
/// position. An automatic domain widened to fit the position's label, so the
/// axis ran to negative kilometres when replay started and moved on every tick.
@MainActor
final class MetricsChartAxisTests: XCTestCase {
    func testTheReplayPositionDoesNotMoveTheXAxis() throws {
        let start = try XCTUnwrap(leftmostSeriesColumn(currentDistance: 0), "no series was drawn")
        for distance in [100.0, 20_000, 39_800] {
            let column = try XCTUnwrap(leftmostSeriesColumn(currentDistance: distance), "no series was drawn")
            XCTAssertEqual(column, start, accuracy: 2, "the series moved at \(distance) m")
        }
    }

    func testTheXDomainIsTheWholeWorkout() {
        XCTAssertEqual(MetricChartXDomain.kilometers(totalDistanceMeters: 41_970), 0...41.97)
        XCTAssertEqual(MetricChartXDomain.kilometers(totalDistanceMeters: 0), 0...0.001)
        XCTAssertEqual(MetricChartXDomain.kilometers(totalDistanceMeters: .nan), 0...0.001)
    }

    func testTheCursorLabelStaysInsideThePlot() {
        func leading(_ ruleX: CGFloat) -> CGFloat {
            MetricChartCursor.labelLeading(ruleX: ruleX, labelWidth: 40, plotWidth: 500)
        }
        XCTAssertEqual(leading(0), 0)
        XCTAssertEqual(leading(250), 230)
        XCTAssertEqual(leading(500), 460)
        XCTAssertEqual(MetricChartCursor.labelLeading(ruleX: 5, labelWidth: 40, plotWidth: 20), 0)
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

        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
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
