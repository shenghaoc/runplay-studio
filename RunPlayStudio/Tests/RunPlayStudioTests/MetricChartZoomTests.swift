import Testing
@testable import RunPlayStudio

/// The visible part of a zoomed distance chart, on a run of 20 km.
@Suite struct MetricChartZoomTests {
    private func zoomed(_ factor: Double, keeping anchor: Double = 0) -> (zoom: MetricChartZoom, start: Double) {
        var zoom = MetricChartZoom(total: 20)
        let start = zoom.zoom(to: factor, keeping: anchor, from: 0)
        return (zoom, start)
    }

    @Test func testZoomingKeepsTheAnchorInPlace() {
        var (zoom, start) = zoomed(4, keeping: 8)
        #expect(zoom.visible(from: start) == 6...11)
        #expect(zoom.distance(atX: 400, plotMinX: 0, plotWidth: 1_000, from: start) == 8)
        start = zoom.zoom(to: 1, keeping: 8, from: start)
        #expect(zoom.visible(from: start) == 0...20)
        #expect(!zoom.isZoomed)
    }

    @Test func testTheVisiblePartStaysInsideTheRun() {
        let (zoom, _) = zoomed(4)
        #expect(zoom.visible(from: -3) == 0...5)
        #expect(zoom.visible(from: 19) == 15...20)
    }

    @Test func testTheZoomHasLimits() {
        let (zoom, _) = zoomed(1_000)
        #expect(zoom.factor == 16)
        #expect(!zoom.canZoomIn)
        #expect(zoomed(0.2).zoom.factor == 1)
        #expect(zoomed(.nan).zoom.factor == 1)
        // A short run shows at least 100 m, and one below that does not zoom.
        var short = MetricChartZoom(total: 0.4)
        _ = short.zoom(to: 16, keeping: 0, from: 0)
        #expect(short.length == 0.1)
        #expect(!MetricChartZoom(total: 0.05).canZoomIn)
    }

    @Test func testTheSeriesGetsFinerInBoundedSteps() {
        #expect([1, 1.2, 2, 3, 8, 16].map { zoomed($0).zoom.detail } == [1, 2, 2, 4, 8, 8])
    }

    /// The plot starts at 50 and is 1,000 wide, and shows 5 km from 10 km on.
    @Test func testAClickGivesTheVisibleDistance() {
        let (zoom, _) = zoomed(4)
        func distance(_ x: Double, width: Double = 1_000) -> Double? {
            zoom.distance(atX: x, plotMinX: 50, plotWidth: width, from: 10)
        }
        #expect(distance(50) == 10)
        #expect(distance(550) == 12.5)
        #expect(distance(0) == 10)
        #expect(distance(2_000) == 15)
        #expect(distance(550, width: 0) == nil)
    }

    @Test func testTheChartFollowsAReplayThatLeavesIt() {
        let (zoom, _) = zoomed(4)
        #expect(zoom.startFollowing(from: 12, to: 14.9, start: 10) == nil)
        #expect(zoom.startFollowing(from: 14.9, to: 15.1, start: 10) == 14.6)
        // Rounding put the replay position just outside an edge.
        #expect(zoom.startFollowing(from: 15.000_000_000_1, to: 15.1, start: 10) == 14.6)
        #expect(zoom.startFollowing(from: 9.999_999_999_9, to: 9.5, start: 10) == 9)
        // The user scrolled away from the replay position.
        #expect(zoom.startFollowing(from: 5, to: 5.1, start: 10) == nil)
        #expect(MetricChartZoom(total: 20).startFollowing(from: 1, to: 2, start: 0) == nil)
        #expect(zoom.startRevealing(5, start: 10) == 4.5)
        #expect(zoom.startRevealing(12, start: 10) == nil)
        #expect(zoom.startRevealing(20, start: 10) == 15)
    }

    /// The chart shows 10 to 15 km and the replay is at 14.9 km when a scroll
    /// begins. The replay leaves the visible part before the scroll ends. The
    /// first scroll ends where it began, the second one away from the replay.
    @Test(arguments: [(end: 10.0, expected: 14.75), (end: 3.0, expected: 3.0)])
    func testAfterAScrollTheChartFollowsAReplayThatLeftIt(end: Double, expected: Double) {
        let viewport = MetricChartViewport()
        viewport.showRun(ofLength: 20, replayPosition: 14.9)
        viewport.pinch(by: 4, keeping: 0)
        viewport.endPinch()
        viewport.start = 10

        viewport.begin(.scroll)
        viewport.replayMoved(to: 15.25)
        #expect(viewport.start == 10)
        viewport.start = end
        viewport.end(.scroll)
        #expect(viewport.start == expected)
    }
}
