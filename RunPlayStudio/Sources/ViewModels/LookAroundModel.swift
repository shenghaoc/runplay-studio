import CoreLocation
import Foundation
import MapKit
import Network
import Observation

/// Why a Look Around request gave no answer.
nonisolated enum LookAroundFailure: Error, Equatable {
    case noNetwork
    case unavailable

    /// MapKit does not document its offline error, so two signs count: a
    /// URL-loading error that means "no connection" anywhere in the error's
    /// chain, or a network path that is not satisfied.
    static func classify(_ error: any Error, networkIsSatisfied: Bool) -> LookAroundFailure {
        guard networkIsSatisfied else { return .noNetwork }
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == NSURLErrorDomain,
               offlineCodes.contains(URLError.Code(rawValue: current.code)) {
                return .noNetwork
            }
            next = current.underlyingErrors.first as NSError?
        }
        return .unavailable
    }

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
        .cannotConnectToHost, .dnsLookupFailed, .timedOut, .dataNotAllowed,
        .internationalRoamingOff
    ]
}

/// The seam between `LookAroundModel` and MapKit, so tests use no network.
struct LookAroundSceneSource<Scene> {
    /// Called on the main actor. A `nil` scene means Apple has no imagery
    /// near the point.
    typealias Completion = @MainActor (Result<Scene?, LookAroundFailure>) -> Void

    /// Starts one request for the scene at a coordinate, and returns the call
    /// that cancels it.
    var request: (CLLocationCoordinate2D, @escaping Completion) -> () -> Void
}

extension LookAroundSceneSource where Scene == MKLookAroundScene {
    /// Asks Apple's map service. This sends the coordinate to Apple.
    ///
    /// The completion-handler call is used, not `await request.scene`: a
    /// cancelled `MKLookAroundSceneRequest` never calls back, so an awaiting
    /// task would never resume, and cancelling that task does not cancel the
    /// request.
    static func mapKit() -> LookAroundSceneSource {
        LookAroundSceneSource { coordinate, completion in
            let request = MKLookAroundSceneRequest(coordinate: coordinate)
            request.getSceneWithCompletionHandler { scene, error in
                if let error {
                    Task(name: "classifyLookAroundFailure") {
                        // A new monitor gives the path of this moment first.
                        for await path in NWPathMonitor() {
                            let satisfied = path.status == .satisfied
                            completion(.failure(.classify(error, networkIsSatisfied: satisfied)))
                            break
                        }
                    }
                } else {
                    completion(.success(scene))
                }
            }
            return { request.cancel() }
        }
    }
}

/// Look Around for one point of a run, requested only when the user asks.
///
/// Replay moves the current point 30 times a second, so nothing here follows
/// it: `look` takes the point at the moment the user asks, and the answer
/// stays until the user asks again or closes the panel.
@Observable
final class LookAroundModel<Scene> {
    enum State {
        case closed
        case loading
        case scene(Scene)
        case noImagery
        case noNetwork
        case unavailable
    }

    private(set) var state: State = .closed
    /// Where on the run the user asked, as text for the panel.
    private(set) var placeLabel = ""
    /// Changes with each request, so a view can tell two answers apart.
    private(set) var requestSerial = 0

    private let source: LookAroundSceneSource<Scene>
    private let announcementPolicy: AccessibilityAnnouncementPolicy
    private var requestedCoordinate: CLLocationCoordinate2D?
    private var cancelRequest: (() -> Void)?

    init(source: LookAroundSceneSource<Scene>, announcementPolicy: AccessibilityAnnouncementPolicy) {
        self.source = source
        self.announcementPolicy = announcementPolicy
    }

    var isOpen: Bool {
        if case .closed = state { return false }
        return true
    }

    /// Requests the scene at `coordinate`, in place of any request in flight.
    func look(at coordinate: CLLocationCoordinate2D, placeLabel: String) {
        cancelRequest?()
        requestSerial &+= 1
        let serial = requestSerial
        requestedCoordinate = coordinate
        self.placeLabel = placeLabel
        state = .loading
        cancelRequest = source.request(coordinate) { [weak self] result in
            // A cancelled MapKit request does not call back, but an answer
            // that was already on its way must not show the wrong place.
            guard let self, serial == self.requestSerial else { return }
            self.cancelRequest = nil
            self.finish(result)
        }
    }

    /// Asks again for the same point, after a failure.
    func retry() {
        guard let requestedCoordinate else { return }
        look(at: requestedCoordinate, placeLabel: placeLabel)
    }

    /// Cancels the request in flight and drops the answer: the user closed
    /// the panel, the run changed, or the map went away.
    func close() {
        cancelRequest?()
        cancelRequest = nil
        requestSerial &+= 1
        requestedCoordinate = nil
        state = .closed
    }

    private func finish(_ result: Result<Scene?, LookAroundFailure>) {
        switch result {
        case .success(let scene?):
            state = .scene(scene)
            announcementPolicy.handle(.lookAroundReady)
        case .success(nil):
            state = .noImagery
            announcementPolicy.handle(.lookAroundNoImagery)
        case .failure(.noNetwork):
            state = .noNetwork
            announcementPolicy.handle(.lookAroundNoNetwork)
        case .failure(.unavailable):
            state = .unavailable
            announcementPolicy.handle(.lookAroundUnavailable)
        }
    }
}
