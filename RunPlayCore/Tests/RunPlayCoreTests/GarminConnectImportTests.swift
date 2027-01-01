import Foundation
import Synchronization
import Testing
import ZIPFoundation
@testable import RunPlayCore

/// Answers the requests of one client in place of Garmin's server.
private final class GarminStub: URLProtocol {
    enum Answer {
        case status(Int, headers: [String: String] = [:], Data = Data())
        case failure(URLError.Code)
        case redirect(to: String)
        case none
    }
    struct Server: Sendable {
        var requests: [URLRequest] = []
        var answer: @Sendable (URLRequest) -> Answer
    }

    private static let servers = Mutex<[String: Server]>([:])
    private static let header = "X-Stub"

    /// A session configuration whose requests reach `answer`.
    static func configuration(_ id: String, answer: @escaping @Sendable (URLRequest) -> Answer) -> URLSessionConfiguration {
        servers.withLock { $0[id] = Server(answer: answer) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GarminStub.self]
        configuration.httpAdditionalHeaders = [header: id]
        return configuration
    }

    static func requests(_ id: String) -> [URLRequest] { servers.withLock { $0[id]?.requests ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.header) ?? ""
        let answer = Self.servers.withLock { servers in
            servers[id]?.requests.append(request)
            return servers[id]?.answer
        }?(request) ?? .none
        guard let url = request.url else { return }
        switch answer {
        case .status(let status, let headers, let body):
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .redirect(let target):
            guard let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target]),
                  let next = URL(string: target) else { return }
            var redirected = request
            redirected.url = next
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            // What the session uses when it does not follow.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case .none:
            break
        }
    }
}

@Suite final class GarminConnectImportTests {
    private let id = UUID().uuidString
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("Garmin-\(UUID().uuidString)")
    private static let start = Date(timeIntervalSince1970: 1_704_096_000) // 2024-01-01 08:00 UTC
    private static let secretKey = "test-key-not-real"
    private static let token = "aGVhZGVy.cGF5bG9hZA.c2lnbmF0dXJl"

    deinit { try? FileManager.default.removeItem(at: root) }

    private var store: SwiftDataWorkoutLibraryStore { SwiftDataWorkoutLibraryStore(rootURL: root) }

    private func service(
        policy: WorkoutArchiveSecurityPolicy = .default, now: @escaping @Sendable () -> Date = { Date() },
        answer: @escaping @Sendable (URLRequest) -> GarminStub.Answer
    ) async -> GarminConnectImportService {
        let client = GarminConnectClient(configuration: GarminStub.configuration(id, answer: answer), now: now)
        await client.use(key: " \(Self.secretKey)\n")
        return GarminConnectImportService(client: client, policy: policy)
    }

    /// A server with these activities, in one page, and a file for each ID.
    private static func server(
        _ activities: String, files: [Int: GarminStub.Answer] = [:]
    ) -> @Sendable (URLRequest) -> GarminStub.Answer {
        { request in
            let path = request.url?.path() ?? ""
            if path.hasSuffix("/token") { return .status(200, Data("\(token)\n".utf8)) }
            if path.hasSuffix("/search/activities") {
                let isFirst = request.url?.query()?.contains("start=0") == true
                return .status(200, Data((isFirst ? activities : "[]").utf8))
            }
            return Int(path.split(separator: "/").last ?? "").flatMap { files[$0] } ?? .status(404)
        }
    }

    private static func activity(_ id: Int, name: String = "Run", minutesLater: Int = 0, more: String = "") -> String {
        let begin = (Int(start.timeIntervalSince1970) + minutesLater * 60) * 1_000
        return #"{"activityId":\#(id),"activityName":"\#(name)","beginTimestamp":\#(begin),"elapsedDuration":60.0\#(more)}"#
    }

    private static func gpx(latitude: Double = 37.77) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RunPlayTest"><trk><name>File name</name><trkseg>
        <trkpt lat="\(latitude)" lon="-122.42"><ele>10</ele><time>2024-01-01T08:00:00Z</time></trkpt>
        <trkpt lat="\(latitude + 0.001)" lon="-122.42"><ele>12</ele><time>2024-01-01T08:00:30Z</time></trkpt>
        <trkpt lat="\(latitude + 0.002)" lon="-122.419"><ele>11</ele><time>2024-01-01T08:01:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """.utf8)
    }

    private static func zip(_ name: String = "1.gpx", _ data: Data = gpx()) throws -> GarminStub.Answer {
        let archive = try Archive(accessMode: .create)
        try archive.addEntry(
            with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate
        ) { position, size in data.subdata(in: Int(position)..<min(Int(position) + size, data.count)) }
        return .status(200, try #require(archive.data))
    }

    private static func stored(_ provider: WorkoutImportProvider, id: String?, minutesLater: Double) -> WorkoutSummary {
        let begin = start.addingTimeInterval(minutesLater * 60)
        return WorkoutSummary(RunWorkout(
            metadata: WorkoutMetadata(startDate: begin, endDate: begin.addingTimeInterval(60)),
            source: .fit,
            importProvenance: WorkoutImportProvenance(provider: provider, providerActivityID: id)
        ))
    }

    // MARK: - List

    @Test func testTheListAsksForRunsAndLeavesOutKnownOnes() async throws {
        let list = [
            Self.activity(1),
            Self.activity(2, minutesLater: 60), // in the library by its ID
            Self.activity(3, minutesLater: 120), // the same time as a Strava run
            Self.activity(4, minutesLater: 180), // overlaps another run
            Self.activity(5, minutesLater: 240, more: #","manualActivity":true"#),
            Self.activity(6, minutesLater: 300), // a Strava run has the same number
            Self.activity(1), // listed twice
            #"{"activityName":"No ID"}"#,
        ].joined(separator: ",")
        let service = await service(answer: Self.server("[\(list)]"))
        let scan = try await service.scan(from: Self.start, timeZone: .gmt, existingWorkouts: [
            Self.stored(.garminConnect, id: "2", minutesLater: 9_000),
            Self.stored(.stravaBulkExport, id: "77", minutesLater: 120),
            Self.stored(.singleFile, id: nil, minutesLater: 180.5),
            Self.stored(.stravaBulkExport, id: "6", minutesLater: 9_100),
        ])
        #expect(scan.newRuns.map(\.activityId) == [1, 6])
        #expect(scan.counts == WorkoutBatchScanCounts(
            newCount: 2, alreadyImportedCount: 2, possibleDuplicateCount: 1, unreadableCount: 2
        ))

        let requests = GarminStub.requests(id)
        #expect(requests.map(\.httpMethod) == ["POST", "GET", "GET"])
        #expect(requests.allSatisfy { $0.url?.scheme == "https" && $0.url?.host() == "personal.connectapi.garmin.com" })
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "ApiKey \(Self.secretKey)")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.token)")
        #expect(requests[1].url?.query() == "start=0&limit=99&startDate=2024-01-01&activityType=running")
        #expect(requests[2].url?.query()?.hasPrefix("start=8&") == true)
    }

    /// A server whose list has these pages, then an empty one.
    private static func pagedServer(_ pages: [String]) -> @Sendable (URLRequest) -> GarminStub.Answer {
        let page = Mutex(0)
        let server = server("[]")
        return { request in
            guard request.url?.path().hasSuffix("/search/activities") == true else { return server(request) }
            let index = page.withLock { $0 += 1; return $0 - 1 }
            return .status(200, Data((index < pages.count ? "[\(pages[index])]" : "[]").utf8))
        }
    }

    @Test func testAListLongerThanTheLimitIsAnError() async throws {
        let pages = (1...3).map { Self.activity($0, minutesLater: -$0 * 60) }
        var policy = WorkoutArchiveSecurityPolicy.default
        policy.maxCandidateActivityCount = 2
        let atLimit = try await service(policy: policy, answer: Self.pagedServer(Array(pages.prefix(2))))
            .scan(from: Self.start, existingWorkouts: [])
        #expect(atLimit.counts.newCount == 2)
        let service = await service(policy: policy, answer: Self.pagedServer(pages))
        await #expect(throws: GarminConnectError.tooManyRuns(limit: 2)) {
            try await service.scan(from: Self.start, existingWorkouts: [])
        }
    }

    @Test func testAPageWithoutAReadableRunDoesNotEndTheList() async throws {
        let damaged = #"{"activityName":"No ID"},{"activityName":"No ID"}"#
        let scan = try await service(answer: Self.pagedServer([damaged, Self.activity(1), damaged, Self.activity(2, minutesLater: 60)]))
            .scan(from: Self.start, existingWorkouts: [])
        #expect(scan.counts == WorkoutBatchScanCounts(newCount: 2, unreadableCount: 4))

        // A server that never sends an empty page does not hold the scan.
        let endless = await service(answer: Self.pagedServer(Array(repeating: damaged, count: 1_000)))
        await #expect(throws: GarminConnectError.unusableAnswer(status: 200)) {
            try await endless.scan(from: Self.start, existingWorkouts: [])
        }
    }

    @Test func testAGarminIDDoesNotHideAStravaRun() {
        var hashes = Set<String>()
        let candidate = WorkoutArchiveCandidate(id: "1", archiveRelativePath: "1.gpx", providerActivityID: "6")
        #expect(!WorkoutArchiveCandidateBuilder.isAlreadyHeld(
            candidate, contentSHA256: "a", existingWorkouts: [Self.stored(.garminConnect, id: "6", minutesLater: 0)],
            seenHashesInBatch: &hashes
        ))
    }

    // MARK: - Import

    @Test func testAnImportSavesTheRunsAndReportsUnreadableOnes() async throws {
        let list = (1...5).map { Self.activity($0, name: "Morning \($0)", minutesLater: $0 * 60) }.joined(separator: ",")
        let service = await service(answer: Self.server("[\(list)]", files: [
            1: try Self.zip(),
            2: .status(200, Data("not a ZIP".utf8)),
            3: try Self.zip("notes.txt"),
            4: try Self.zip("again.gpx"), // the content of run 1
            // 5 has no file: 404
        ]))
        let scan = try await service.scan(from: Self.start, existingWorkouts: [])
        let report = try await service.importNewRuns(
            of: scan, existingWorkouts: [], storeActor: WorkoutLibraryStoreActor(store: store)
        )
        #expect(report.importedCount == 1)
        #expect(report.skippedCount == 1)
        #expect(report.failures.map(\.name) == ["Morning 2", "Morning 3", "Morning 5"])
        #expect(report.stopReason == nil)

        let saved = try await WorkoutLibraryStoreActor(store: store).loadWorkout(id: #require(report.importedWorkoutIDs.first))
        #expect(saved.metadata.name == "Morning 1")
        #expect(saved.importProvenance?.provider == .garminConnect)
        #expect(saved.importProvenance?.providerActivityID == "1")

        let again = try await service.scan(from: Self.start, existingWorkouts: [WorkoutSummary(saved)])
        #expect(!again.newRuns.map(\.activityId).contains(1))
    }

    @Test func testTheArchiveLimitsApplyToADownload() async throws {
        var ratio = WorkoutArchiveSecurityPolicy.default
        ratio.maxCompressionRatio = 1
        var size = WorkoutArchiveSecurityPolicy.default
        size.maxCompressedEntryBytes = 100
        for policy in [ratio, size] {
            let service = await service(policy: policy, answer: Self.server("[\(Self.activity(1))]", files: [1: try Self.zip()]))
            let scan = try await service.scan(from: Self.start, existingWorkouts: [])
            let report = try await service.importNewRuns(
                of: scan, existingWorkouts: [], storeActor: WorkoutLibraryStoreActor(store: store)
            )
            #expect(report.failures.count == 1)
            #expect(try store.loadState() == nil)
        }
    }

    /// Garmin's limit can be lower than a first import, so the runs that are
    /// complete are kept.
    @Test func testAPauseThatGarminAsksForKeepsTheCompleteRuns() async throws {
        let list = (1...3).map { Self.activity($0, minutesLater: $0 * 60) }.joined(separator: ",")
        let service = await service(now: { Self.start }, answer: Self.server("[\(list)]", files: [
            1: try Self.zip(), 2: .status(429, headers: ["Retry-After": "120"]), 3: try Self.zip("3.gpx", Self.gpx(latitude: 40)),
        ]))
        let scan = try await service.scan(from: Self.start, existingWorkouts: [])
        let report = try await service.importNewRuns(
            of: scan, existingWorkouts: [], storeActor: WorkoutLibraryStoreActor(store: store)
        )
        let pause = GarminConnectError.tooManyRequests(until: Self.start.addingTimeInterval(120))
        #expect(report.importedCount == 1)
        #expect(report.untriedCount == 2)
        #expect(report.stopReason == pause.localizedDescription)

        // Until then nothing more is sent.
        let sent = GarminStub.requests(id).count
        await #expect(throws: pause) { try await service.scan(from: Self.start, existingWorkouts: []) }
        #expect(GarminStub.requests(id).count == sent)
    }

    /// The next import starts at the newest saved run, so it would skip a run
    /// that a passing server error left out.
    @Test func testAServerErrorEndsTheImportAndKeepsTheCompleteRuns() async throws {
        let list = (1...3).map { Self.activity($0, minutesLater: $0 * 60) }.joined(separator: ",")
        let service = await service(answer: Self.server("[\(list)]", files: [
            1: try Self.zip(), 2: .status(503), 3: try Self.zip("3.gpx", Self.gpx(latitude: 40)),
        ]))
        let scan = try await service.scan(from: Self.start, existingWorkouts: [])
        let report = try await service.importNewRuns(
            of: scan, existingWorkouts: [], storeActor: WorkoutLibraryStoreActor(store: store)
        )
        #expect(report.importedCount == 1)
        #expect(report.untriedCount == 2)
        #expect(report.failures.isEmpty)
        #expect(report.stopReason == GarminConnectError.unusableAnswer(status: 503).localizedDescription)
    }

    @Test func testCancellingADownloadSavesNothing() async throws {
        let list = [Self.activity(1), Self.activity(2, minutesLater: 60)].joined(separator: ",")
        // The second download never answers.
        let service = await service(answer: Self.server("[\(list)]", files: [1: try Self.zip(), 2: .none]))
        let scan = try await service.scan(from: Self.start, existingWorkouts: [])
        let store = store
        let task = Task {
            try await service.importNewRuns(of: scan, existingWorkouts: [], storeActor: WorkoutLibraryStoreActor(store: store))
        }
        while !GarminStub.requests(id).contains(where: { $0.url?.lastPathComponent == "2" }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        #expect(try await task.value.wasCancelled)
        #expect(try store.loadState() == nil)
    }

    // MARK: - Errors

    @Test(arguments: [
        (GarminStub.Answer.status(401), GarminConnectError.keyRejected),
        (.status(200, Data("<html>".utf8)), .unusableAnswer(status: 200)),
        (.status(500), .unusableAnswer(status: 500)),
        (.failure(.notConnectedToInternet), .noConnection),
        (.status(429, headers: ["Retry-After": "Mon, 01 Jan 2024 09:00:00 GMT"]), .tooManyRequests(until: start.addingTimeInterval(3_600))),
        (.status(429), .tooManyRequests(until: nil)),
        (.redirect(to: "https://example.com/token"), .unusableAnswer(status: 302)),
    ] as [(GarminStub.Answer, GarminConnectError)])
    fileprivate func testEachRefusalOfTheKeyRequestIsNamed(answer: GarminStub.Answer, error: GarminConnectError) async throws {
        let service = await service(now: { Self.start }, answer: { _ in answer })
        await #expect(throws: error) { try await service.scan(from: Self.start, existingWorkouts: []) }
        #expect(GarminStub.requests(id).count == 1)
        #expect(!error.localizedDescription.contains(Self.secretKey))
    }

    @Test func testAnEndedTokenIsReplacedOnce() async throws {
        let tokenRequests = Mutex(0)
        let server = Self.server("[\(Self.activity(1))]")
        let service = await service { request in
            guard request.httpMethod == "POST" else {
                // The token of the first scan is refused in the second one.
                let isOld = request.value(forHTTPHeaderField: "Authorization") == "Bearer a.b.1"
                return isOld && GarminStub.requests(request.value(forHTTPHeaderField: "X-Stub") ?? "").count > 3 ? .status(401) : server(request)
            }
            let count = tokenRequests.withLock { $0 += 1; return $0 }
            return .status(200, Data("a.b.\(count)".utf8))
        }
        _ = try await service.scan(from: Self.start, existingWorkouts: [])
        let second = try await service.scan(from: Self.start, existingWorkouts: [])
        #expect(second.newRuns.count == 1)
        #expect(tokenRequests.withLock { $0 } == 2)
    }

    @Test func testAKeyThatCannotStandInAHeaderIsNotSent() async throws {
        let client = GarminConnectClient(configuration: GarminStub.configuration(id) { _ in .none })
        for key in ["", "a b", "密钥"] {
            await client.use(key: key)
            await #expect(throws: GarminConnectError.keyRejected) { try await client.runs(from: "2024-01-01", offset: 0) }
        }
        #expect(GarminStub.requests(id).isEmpty)
    }
}
