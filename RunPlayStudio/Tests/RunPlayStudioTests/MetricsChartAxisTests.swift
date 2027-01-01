import CoreGraphics
import SwiftUI
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The distance chart's x axis belongs to the workout, not to the replay
/// position. An automatic domain would widen to fit the position's label, so
/// the axis would run to negative kilometres when replay starts and move on
/// every tick.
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

    /// A short run's marks are less than a kilometre apart. Whole numbers would
    /// label them 0, 0, 1, 1.
    @Test func testDistanceMarksKeepTheDecimalsTheyNeed() {
        let locale = Locale(identifier: "en_US")
        let labels = [0, 0.5, 1, 1.25, 40].map { DistanceAxisLabel.text(kilometers: $0, locale: locale) }
        #expect(labels == ["0 km", "0.5 km", "1 km", "1.25 km", "40 km"])
    }

    /// A flat run's marks are half a metre apart, and whole numbers would label
    /// two of them "20 m". Speed marks can be 0.05 apart.
    @Test func testValueMarksKeepTheDecimalsTheyNeed() {
        let locale = Locale(identifier: "en_US")
        func labels(_ metric: MetricsChartView.MetricType, _ ticks: [Double]) -> [String] {
            ticks.map { metric.axisLabel($0, locale: locale) }
        }
        #expect(labels(.elevation, [20, 20.5, 21]) == ["20 m", "20.5 m", "21 m"])
        #expect(labels(.heartRate, [20, 20.5, 21]) == ["20", "20.5", "21"])
        #expect(labels(.power, [20, 20.5, 21]) == ["20", "20.5", "21"])
        #expect(labels(.speed, [3.0, 3.05, 3.1]) == ["3.0", "3.05", "3.1"])
        #expect(labels(.pace, [0, 65.9, 330, 3_661]) == ["0:00", "1:05", "5:30", "61:01"])
        #expect(AxisTickLabel.number(-0.5, locale: locale) == "-0.5")
        #expect(AxisTickLabel.number(20.123, locale: locale) == "20.12")
    }

    /// Points that share a distance, as while the runner stands still, must not
    /// be stacked: their sum would set the y axis.
    @Test func testPointsAtOneDistanceDoNotStretchTheYAxis() throws {
        func points(standing: Int) -> [MetricChartDataPoint] {
            let distances = (0...20).map(Double.init) + Array(repeating: 20, count: standing) + (21...40).map(Double.init)
            return distances.enumerated().map {
                MetricChartDataPoint(id: $0.offset, distanceKm: $0.element, value: 100 + Double($0.offset % 2), seriesID: 1)
            }
        }
        let moving = try #require(try seriesRows(points(standing: 0)))
        let standing = try #require(try seriesRows(points(standing: 30)))
        // The curve swings a few pixels at the repeated distance.
        #expect(abs(moving.lowerBound - standing.lowerBound) <= 20)
        #expect(abs(moving.upperBound - standing.upperBound) <= 20)
    }

    @Test func testLeavingTheJumpFieldSeeksOnlyAnEditedDistance() {
        var field = SeekDistanceText()
        field.show(meters: 1_234)
        #expect(field.text == "1.23")
        #expect(!field.isEdited)

        field.text = "2,5"
        #expect(field.isEdited)
        #expect(field.meters(upTo: 5_000) == 2_500)
        #expect(field.meters(upTo: 2_000) == nil)

        field.show(meters: 2_500)
        #expect(!field.isEdited)
    }

    /// The total reads "4.03 km" for a run of 4,030 m and for one of 4,026 m.
    /// Typing that total must reach the end of both.
    @Test func testTheJumpFieldAcceptsTheTotalAsShown() {
        var field = SeekDistanceText()
        field.text = "4.03"
        #expect(field.meters(upTo: 4_030) == 4_030)
        #expect(field.meters(upTo: 4_026) == 4_026)

        field.text = "4.04"
        #expect(field.meters(upTo: 4_026) == nil)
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
            smoothedSpeed: analysis.smoothedSpeed,
            summary: workout.summary,
            currentMetrics: SelectedMetrics(distanceMeters: currentDistance)
        )
        .frame(width: 800, height: 400)
        .environment(\.colorScheme, .light)

        // The chart builds its data in `onAppear`, which the renderer runs.
        return try seriesBounds(in: view)?.columns.lowerBound
    }

    /// The pixel rows the elevation series covers when these points are drawn.
    private func seriesRows(_ points: [MetricChartDataPoint]) throws -> ClosedRange<Int>? {
        let view = MetricSeriesChart(
            points: points, metric: .elevation, usesStepInterpolation: false,
            xDomain: 0...40, highlightedRangeMeters: nil
        )
        .frame(width: 800, height: 400)
        .environment(\.colorScheme, .light)
        return try seriesBounds(in: view)?.rows
    }

    /// The pixels that hold the elevation series' colour.
    private func seriesBounds(in view: some View) throws -> (columns: ClosedRange<Int>, rows: ClosedRange<Int>)? {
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
        func holdsSeries(_ column: Int, _ row: Int) -> Bool {
            let pixel = pixels + (row * width + column) * 4
            let red = Int(pixel[0]), green = Int(pixel[1]), blue = Int(pixel[2])
            return green - red > 64 && green - blue > 38
        }
        let columns = (0..<width).filter { column in (0..<height).contains { holdsSeries(column, $0) } }
        let rows = (0..<height).filter { row in (0..<width).contains { holdsSeries($0, row) } }
        guard let left = columns.first, let right = columns.last,
              let top = rows.first, let bottom = rows.last else { return nil }
        return (left...right, top...bottom)
    }
}
