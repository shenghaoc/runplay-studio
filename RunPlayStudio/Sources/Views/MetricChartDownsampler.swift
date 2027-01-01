import Accelerate
import CoreGraphics
import RunPlayCore

/// Thins the metric chart's series to what its width can show.
///
/// Swift Charts lays out every mark, so a metric switch on a long run would
/// hold the main thread. The x domain is cut into columns about a point wide,
/// and each column of each continuous series keeps its lowest and highest point, so no
/// peak is lost. A series also keeps its first and last point, so lines still
/// start and stop, and gaps still open, where they did.
///
/// Only the drawn marks are thinned. The spoken summary and the readouts are
/// computed from the whole series.
enum MetricChartDownsampler {
    /// The column count used until the chart's width is known.
    nonisolated static let defaultColumns = 1_000

    /// Widths are rounded up to this step, so resizing the window does not
    /// thin the series again at every pixel.
    nonisolated private static let columnStep = 100

    /// The number of columns for a chart `width` points wide.
    nonisolated static func columns(forWidth width: CGFloat) -> Int {
        guard width.isFinite, width > 0 else { return defaultColumns }
        return Int((width / CGFloat(columnStep)).rounded(.up)) * columnStep
    }

    /// `points` thinned to at most two per column and series, and the ends of
    /// each series. Points are in route order, so `distanceKm` does not
    /// decrease. A series that already fits is returned unchanged.
    static func downsample(
        _ points: [MetricChartDataPoint],
        xDomain: ClosedRange<Double>,
        columns: Int
    ) -> [MetricChartDataPoint] {
        let span = xDomain.upperBound - xDomain.lowerBound
        guard columns > 0, span > 0, points.count > columns * 2 else { return points }

        func column(_ point: MetricChartDataPoint) -> Int {
            let position = (point.distanceKm - xDomain.lowerBound) / span * Double(columns)
            return Int(min(max(position, 0), Double(columns - 1)))
        }

        let values = points.map(\.value)
        var kept: [MetricChartDataPoint] = []
        kept.reserveCapacity(min(points.count, columns * 2))
        var start = points.startIndex
        while start < points.endIndex {
            let seriesID = points[start].seriesID
            let bucket = column(points[start])
            var end = start + 1
            while end < points.endIndex, points[end].seriesID == seriesID, column(points[end]) == bucket {
                end += 1
            }
            let startsSeries = start == points.startIndex || points[start - 1].seriesID != seriesID
            let endsSeries = end == points.endIndex || points[end].seriesID != seriesID
            for index in keptIndices(of: values, in: start..<end, startsSeries: startsSeries, endsSeries: endsSeries) {
                kept.append(points[index])
            }
            start = end
        }
        return kept
    }

    /// The indices one column keeps, in route order.
    private static func keptIndices(
        of values: [Double],
        in range: Range<Int>,
        startsSeries: Bool,
        endsSeries: Bool
    ) -> [Int] {
        // vDSP counts from the start of the slice, and the first of equal
        // values wins.
        let column = values[range]
        var indices: Set<Int> = [
            range.lowerBound + Int(vDSP.indexOfMinimum(column).0),
            range.lowerBound + Int(vDSP.indexOfMaximum(column).0)
        ]
        if startsSeries { indices.insert(range.lowerBound) }
        if endsSeries { indices.insert(range.upperBound - 1) }
        return indices.sorted()
    }
}
