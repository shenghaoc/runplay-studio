import Foundation
import AppKit
import Testing
@testable import RunPlayStudio

/// `@MainActor` because the test reads `MapReferenceView.routeColorSymbolName`,
/// a static on a SwiftUI `View`, which is main-actor isolated. Swift 6.4 only
/// warns about reading it from an assertion's autoclosure; Swift 6.3.3 rejects
/// it. Marking the suite matches the other main-actor suites and is correct on
/// both.
@Suite struct DecorativeMenuSymbolTests {

    @Test func testRouteColorSymbolResolvesWithBlankDescription() throws {
        // A missing symbol would fall back to `Image(systemName:)`, which
        // brings back the generated "Paint palette" description.
        let image = try #require(
            DecorativeMenuSymbol.nsImage(systemName: MapReferenceView.routeColorSymbolName)
        )
        #expect(
            image.accessibilityDescription == DecorativeMenuSymbol.blankAccessibilityDescription
        )
        // AppKit treats an empty description as missing and synthesises one
        // from the symbol name; the blank must survive and speak nothing.
        #expect(image.accessibilityDescription == " ")
    }

    @Test func testUnknownSymbolHasNoImage() {
        #expect(DecorativeMenuSymbol.nsImage(systemName: "not.a.real.symbol.name") == nil)
    }
}
