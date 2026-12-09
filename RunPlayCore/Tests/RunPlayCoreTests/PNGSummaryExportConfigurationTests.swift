import XCTest
@testable import RunPlayCore

final class PNGSummaryExportConfigurationTests: XCTestCase {

    /// The card is map-inclusive only when the user asked for a map and a
    /// map image exists.
    func testConfigurationLayoutHelpers() {
        let config = PNGSummaryExportConfiguration(includeMap: true, appearance: .dark, routeColorMode: .pace)
        XCTAssertEqual(config.layout(hasMapImage: true), .mapInclusive)
        XCTAssertEqual(config.layout(hasMapImage: false), .metricsOnly)
    }
}
