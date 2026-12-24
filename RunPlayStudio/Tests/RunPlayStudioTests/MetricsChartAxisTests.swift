import CoreGraphics
import SwiftUI
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The distance chart's x axis belongs to the workout, not to the replay
/// position. An automatic domain widened to fit the position's label, so the
/// axis ran to negative kilometres when replay started and moved on every tick.
@Suite struct MetricsChartAxisTests {
    @Test(arguments: [100.0, 20_000, 39_800])
    func testTheReplayPositionDoesNotMoveTheXAxis(distance: Double) throws {
        let start = try #require(try leftmostSeriesColumn(currentDistance: 0), "no series was drawn")
        let column = try #require(try leftmostSeriesColumn(currentDistance: distance), "no series was drawn")
        #expect(abs(column - start) <= 2, "the series moved at \(distance) m")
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
        let workout = RunWorkout(routePoints: points)
        let analysis = WorkoutAnalysisContext(workout: workout)
        let view = MetricsChartView(
            routePoints: points,
            timeline: analysis.timeline,
            smoothedSpeed: analysis.smoothedSpeed,
            summary: workout.summary,
            currentDistance: currentDistance
        )
        .frame(width: 800, height: 400)
        .environment(\.colorScheme, .light)

        // The chart builds its data in `onAppear`, which the renderer runs.
        let image = try #require(ImageRenderer(content: view).cgImage)
        let width = image.width
        let height = image.height
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<width).first { column in
            (0..<height).contains { row in
                let pixel = pixels + (row * width + column) * 4
                let red = Int(pixel[0]), green = Int(pixel[1]), blue = Int(pixel[2])
                return green - red > 64 && green - blue > 38
            }
        }
    }
}
