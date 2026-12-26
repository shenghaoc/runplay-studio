import CoreLocation
import Foundation
import MapKit
import Testing
@testable import RunPlayStudio

/// The model is tested through its seam: no test here reaches the network.
@Suite struct LookAroundModelTests {
    private let first = CLLocationCoordinate2D(latitude: 37.77, longitude: -122.42)
    private let second = CLLocationCoordinate2D(latitude: 37.78, longitude: -122.41)

    @Test func testNothingIsRequestedUntilTheUserAsks() {
        let source = FakeSceneSource()
        let model = makeModel(source)

        #expect(!model.isOpen)
        #expect(source.requests.isEmpty)
    }

    @Test func testAnAnswerShowsTheSceneOfTheRequestedPoint() {
        let source = FakeSceneSource()
        let recorder = RecordingAccessibilityAnnouncer()
        let model = makeModel(source, announcer: recorder)

        model.look(at: first, placeLabel: "Look Around at 1.00 km")
        #expect(model.isLoading)
        #expect(model.placeLabel == "Look Around at 1.00 km")
        #expect(source.requests.map(\.coordinate.latitude) == [first.latitude])

        source.requests[0].complete(.success("scene at first"))
        #expect(model.shownScene == "scene at first")
        #expect(recorder.messages == ["Look Around imagery loaded."])
    }

    @Test func testNoImageryIsItsOwnState() {
        let source = FakeSceneSource()
        let recorder = RecordingAccessibilityAnnouncer()
        let model = makeModel(source, announcer: recorder)

        model.look(at: first, placeLabel: "")
        source.requests[0].complete(.success(nil))

        guard case .noImagery = model.state else {
            Issue.record("expected no imagery, got \(model.state)")
            return
        }
        #expect(model.isOpen)
        #expect(recorder.messages == ["No Look Around imagery here."])
    }

    @Test(arguments: [LookAroundFailure.noNetwork, .unavailable])
    func testEachFailureHasItsOwnStateAndCanBeRetried(failure: LookAroundFailure) {
        let source = FakeSceneSource()
        let model = makeModel(source)

        model.look(at: first, placeLabel: "")
        source.requests[0].complete(.failure(failure))

        switch (failure, model.state) {
        case (.noNetwork, .noNetwork), (.unavailable, .unavailable): break
        default: Issue.record("\(failure) gave \(model.state)")
        }

        model.retry()
        #expect(model.isLoading)
        #expect(source.requests.count == 2)
        #expect(source.requests[1].coordinate.latitude == first.latitude)
        source.requests[1].complete(.success("scene after retry"))
        #expect(model.shownScene == "scene after retry")
    }

    @Test func testANewerRequestCancelsTheOneInFlight() {
        let source = FakeSceneSource()
        let model = makeModel(source)

        model.look(at: first, placeLabel: "first")
        model.look(at: second, placeLabel: "second")

        #expect(source.requests.map(\.isCancelled) == [true, false])
        #expect(model.placeLabel == "second")
        #expect(model.isLoading)
    }

    /// MapKit drops a cancelled request's answer; a source that does not must
    /// still never show the earlier place.
    @Test func testALateAnswerNeverShowsTheWrongPlace() {
        let source = FakeSceneSource()
        let model = makeModel(source)

        model.look(at: first, placeLabel: "first")
        model.look(at: second, placeLabel: "second")
        source.requests[0].complete(.success("scene at first"))
        #expect(model.isLoading, "the first answer is ignored")

        source.requests[1].complete(.success("scene at second"))
        #expect(model.shownScene == "scene at second")

        source.requests[0].complete(.success(nil))
        #expect(model.shownScene == "scene at second", "a late answer does not replace the shown scene")
    }

    /// The run changed, or the map went away.
    @Test func testClosingCancelsTheRequestAndIgnoresItsAnswer() {
        let source = FakeSceneSource()
        let recorder = RecordingAccessibilityAnnouncer()
        let model = makeModel(source, announcer: recorder)

        model.look(at: first, placeLabel: "first")
        model.close()

        #expect(source.requests[0].isCancelled)
        #expect(!model.isOpen)
        source.requests[0].complete(.success("scene at first"))
        #expect(!model.isOpen, "an answer after closing opens nothing")
        #expect(recorder.messages.isEmpty)

        model.retry()
        #expect(source.requests.count == 1, "nothing is left to retry")
    }

    /// Replay moves the point; only another request replaces the scene.
    @Test func testAShownSceneStaysUntilTheUserAsksAgain() {
        let source = FakeSceneSource()
        let model = makeModel(source)

        model.look(at: first, placeLabel: "first")
        source.requests[0].complete(.success("scene at first"))
        let serial = model.requestSerial
        #expect(source.requests.count == 1)
        #expect(model.shownScene == "scene at first")

        model.look(at: second, placeLabel: "second")
        #expect(model.requestSerial != serial)
        source.requests[1].complete(.success("scene at second"))
        #expect(model.shownScene == "scene at second")
    }

    @Test func testFailuresAreClassifiedByErrorAndByNetworkPath() {
        let offline = URLError(.notConnectedToInternet)
        let wrapped = NSError(
            domain: MKErrorDomain,
            code: Int(MKError.Code.serverFailure.rawValue),
            userInfo: [NSUnderlyingErrorKey: offline as NSError]
        )
        let server = NSError(domain: MKErrorDomain, code: Int(MKError.Code.serverFailure.rawValue))

        #expect(LookAroundFailure.classify(offline, networkIsSatisfied: true) == .noNetwork)
        #expect(LookAroundFailure.classify(wrapped, networkIsSatisfied: true) == .noNetwork)
        #expect(LookAroundFailure.classify(server, networkIsSatisfied: false) == .noNetwork)
        #expect(LookAroundFailure.classify(server, networkIsSatisfied: true) == .unavailable)
        #expect(LookAroundFailure.classify(URLError(.badServerResponse), networkIsSatisfied: true) == .unavailable)
    }

    private func makeModel(
        _ source: FakeSceneSource,
        announcer: RecordingAccessibilityAnnouncer = RecordingAccessibilityAnnouncer()
    ) -> LookAroundModel<String> {
        LookAroundModel(
            source: source.source,
            announcementPolicy: AccessibilityAnnouncementPolicy(announcer: announcer)
        )
    }
}

private extension LookAroundModel {
    var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    var shownScene: Scene? {
        if case .scene(let scene) = state { return scene }
        return nil
    }
}

/// Records each request and lets the test answer it at any time, also after
/// it was cancelled.
private final class FakeSceneSource {
    final class Request {
        let coordinate: CLLocationCoordinate2D
        let complete: LookAroundSceneSource<String>.Completion
        var isCancelled = false

        init(coordinate: CLLocationCoordinate2D, complete: @escaping LookAroundSceneSource<String>.Completion) {
            self.coordinate = coordinate
            self.complete = complete
        }
    }

    private(set) var requests: [Request] = []

    var source: LookAroundSceneSource<String> {
        LookAroundSceneSource { coordinate, completion in
            let request = Request(coordinate: coordinate, complete: completion)
            self.requests.append(request)
            return { request.isCancelled = true }
        }
    }
}
