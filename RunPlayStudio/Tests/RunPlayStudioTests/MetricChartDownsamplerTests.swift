import XCTest
@testable import RunPlayStudio

final class MetricChartDownsamplerTests: XCTestCase {

    /// `count` points spread over 0...10 km, one series unless `series` says so.
    private func points(
        _ count: Int,
        series: (Int) -> Int = { _ in 1 },
        value: (Int) -> Double = { Double($0 % 17) }
    ) -> [MetricChartDataPoint] {
        (0..<count).map { index in
            MetricChartDataPoint(
                id: index,
                distanceKm: Double(index) * 10 / Double(count - 1),
                value: value(index),
                seriesID: series(index)
            )
        }
    }

    private let domain: ClosedRange<Double> = 0...10

    func testSeriesThatAlreadyFitsIsUnchanged() {
        let input = points(200)
        XCTAssertEqual(MetricChartDownsampler.downsample(input, xDomain: domain, columns: 100), input)
    }

    func testKeepsTwoPointsAColumnInRouteOrder() {
        let output = MetricChartDownsampler.downsample(points(10_000), xDomain: domain, columns: 100)

        // Two a column, plus the two ends of the series.
        XCTAssertLessThanOrEqual(output.count, 202)
        XCTAssertGreaterThan(output.count, 100)
        XCTAssertEqual(output.map(\.id), output.map(\.id).sorted())
        XCTAssertEqual(Set(output.map(\.id)).count, output.count)
    }

    func testKeepsEachColumnsExtremes() {
        let input = points(10_000, value: { index in
            switch index {
            case 4_321: return 500
            case 7_654: return -500
            default: return Double(index % 17)
            }
        })

        let output = MetricChartDownsampler.downsample(input, xDomain: domain, columns: 100)

        XCTAssertEqual(output.map(\.value).max(), 500)
        XCTAssertEqual(output.map(\.value).min(), -500)
        XCTAssertTrue(output.contains { $0.id == 4_321 })
        XCTAssertTrue(output.contains { $0.id == 7_654 })
    }

    func testKeepsEachSeriesAndItsEnds() {
        // A recording gap in the middle of a column starts a new series.
        let input = points(10_000, series: { $0 < 5_050 ? 1 : 2 }, value: { _ in 100 })

        let output = MetricChartDownsampler.downsample(input, xDomain: domain, columns: 100)

        XCTAssertEqual(output.filter { $0.seriesID == 1 }.first?.id, 0)
        XCTAssertEqual(output.filter { $0.seriesID == 1 }.last?.id, 5_049)
        XCTAssertEqual(output.filter { $0.seriesID == 2 }.first?.id, 5_050)
        XCTAssertEqual(output.filter { $0.seriesID == 2 }.last?.id, 9_999)
    }

    func testSeriesShorterThanAColumnSurvives() {
        let input = points(10_000, series: { index in
            index < 3_000 ? 1 : (index < 3_002 ? 2 : 3)
        })

        let output = MetricChartDownsampler.downsample(input, xDomain: domain, columns: 100)

        XCTAssertEqual(output.filter { $0.seriesID == 2 }.map(\.id), [3_000, 3_001])
    }

    func testPointsOnAndBeyondTheDomainEdgesAreKept() {
        let input = points(1_000)

        // The last point sits on the upper bound; the narrower domain puts
        // points on both sides of it.
        for domain in [0...10, 2...8] as [ClosedRange<Double>] {
            let output = MetricChartDownsampler.downsample(input, xDomain: domain, columns: 100)
            XCTAssertEqual(output.first?.id, 0)
            XCTAssertEqual(output.last?.id, 999)
        }
    }

    func testDomainWithoutWidthLeavesTheSeries() {
        let input = points(1_000)

        XCTAssertEqual(MetricChartDownsampler.downsample(input, xDomain: 0...0, columns: 100), input)
        XCTAssertEqual(MetricChartDownsampler.downsample(input, xDomain: domain, columns: 0), input)
    }

    func testColumnsFollowTheWidthInSteps() {
        XCTAssertEqual(MetricChartDownsampler.columns(forWidth: 901), 1_000)
        XCTAssertEqual(MetricChartDownsampler.columns(forWidth: 1_000), 1_000)
        XCTAssertEqual(MetricChartDownsampler.columns(forWidth: 1), 100)
        XCTAssertEqual(MetricChartDownsampler.columns(forWidth: 0), MetricChartDownsampler.defaultColumns)
    }
}
