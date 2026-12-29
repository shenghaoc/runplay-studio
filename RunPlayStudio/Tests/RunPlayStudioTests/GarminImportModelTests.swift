import Foundation
import RunPlayCore
import Synchronization
import Testing
@testable import RunPlayStudio

/// The Garmin import through the import model: the key, the import screen and
/// the messages. `RunPlayCore` tests the requests and the import itself.
@Suite(.serialized) final class GarminImportModelTests {

    /// Answers every request in place of Garmin's server.
    private nonisolated final class Server: URLProtocol {
        /// The status of the token request; every other request succeeds.
        static let tokenStatus = Mutex(200)
        static let keys = Mutex<[String]>([])
        /// The user's runs: noon on day `id` of January 2024. Garmin lists the
        /// newest first. Run 9 has no start time in the list.
        static let runs = Mutex<[Int]>([])
        /// Garmin then asks for a pause.
        static let downloadsBeforePause = Mutex(Int.max)

        private static func list(from startDate: String) -> String {
            let runs = runs.withLock { $0 }.filter { $0 == 9 || String(format: "2024-01-%02d", $0) >= startDate }
            return "[" + runs.sorted(by: >).map { id in
                let begin = id == 9 ? "" : #","beginTimestamp":\#((1_704_110_400 + (id - 1) * 86_400) * 1_000)"#
                return #"{"activityId":\#(id),"activityName":"Loop \#(id)"\#(begin)}"#
            }.joined(separator: ",") + "]"
        }

        static let files = Mutex<[Int: Data]>([:])

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            guard let url = request.url else { return }
            let isToken = url.path().hasSuffix("/token")
            if isToken, let key = request.value(forHTTPHeaderField: "Authorization") {
                Self.keys.withLock { $0.append(key) }
            }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            var status = 200
            var body = Data("[]".utf8)
            if isToken {
                status = Self.tokenStatus.withLock { $0 }
                body = Data("a.b.c".utf8)
            } else if let id = Int(url.lastPathComponent) {
                let isAllowed = Self.downloadsBeforePause.withLock { $0 -= 1; return $0 >= 0 }
                if isAllowed { body = Self.files.withLock { $0[id] ?? Data() } } else { status = 429 }
            } else if query.contains(URLQueryItem(name: "start", value: "0")) {
                body = Data(Self.list(from: query.first { $0.name == "startDate" }?.value ?? "").utf8)
            }
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// A key store in memory, so no test touches the keychain.
    private nonisolated final class MemoryKey: Sendable {
        let key: Mutex<String?>
        init(_ key: String?) { self.key = Mutex(key) }
        var store: GarminKeyStore {
            GarminKeyStore(
                hasKey: { self.key.withLock { $0 != nil } },
                load: { self.key.withLock { $0 } },
                save: { new in self.key.withLock { $0 = new } },
                remove: { self.key.withLock { $0 = nil } }
            )
        }
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("GarminModel-\(UUID().uuidString)")

    init() {
        Server.tokenStatus.withLock { $0 = 200 }
        Server.keys.withLock { $0 = [] }
        Server.runs.withLock { $0 = [1] }
        Server.downloadsBeforePause.withLock { $0 = .max }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private static func file(_ id: Int) -> Data {
        let points = (0..<3).map {
            #"<trkpt lat="\#(37 + Double(id * 10 + $0) / 1_000)" lon="-122.4"><time>2024-01-0\#(id)T12:00:\#($0)0Z</time></trkpt>"#
        }
        return StoredZip.build([(path: "\(id).gpx", data: Data("<gpx version=\"1.1\"><trk><trkseg>\(points.joined())</trkseg></trk></gpx>".utf8))])
    }

    private func makeAppState(_ key: MemoryKey) -> AppState { makeAppState(key.store) }

    private func makeAppState(_ keyStore: GarminKeyStore) -> AppState {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Server.self]
        return AppState(
            storeActor: WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: root)),
            importService: WorkoutImportService(),
            garminService: GarminConnectImportService(client: GarminConnectClient(configuration: configuration)),
            garminKeyStore: keyStore,
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
    }

    @Test func testANewKeyIsSavedAndTheRunsAreShown() async throws {
        let key = MemoryKey(nil)
        let appState = makeAppState(key)
        let imports = appState.imports
        await imports.beginGarminSetup()
        #expect(imports.garminSetup?.hasKey == false)
        #expect(appState.isModalPresentationActive)

        imports.beginGarminScan(newKey: "first", from: .distantPast)
        await imports.batchTask?.value
        #expect(key.key.withLock { $0 } == "first")
        #expect(imports.batchSession?.counts.newCount == 1)
        #expect(imports.batchSession?.fileName == "Garmin Connect")

        // The next import uses the saved key.
        imports.cancelBatchImport()
        await imports.beginGarminSetup()
        #expect(imports.garminSetup?.hasKey == true)
        await imports.removeGarminKey()
        #expect(imports.garminSetup?.hasKey == false)
        #expect(key.key.withLock { $0 } == nil)
        imports.cancelBatchImport()
        #expect(!imports.isPresentingImportSession)
        #expect(appState.errors.isEmpty)
    }

    /// The next import starts at the newest run from Garmin, so an import that
    /// Garmin cuts short must save the oldest runs.
    @Test func testTheImportAfterAnInterruptedOneGetsEveryMissingRun() async throws {
        let appState = makeAppState(MemoryKey("key"))
        let imports = appState.imports
        let runs = [1, 2, 3, 4, 9]
        let files = Dictionary(uniqueKeysWithValues: runs.map { ($0, Self.file($0)) })
        Server.runs.withLock { $0 = runs }
        Server.files.withLock { $0 = files }
        Server.downloadsBeforePause.withLock { $0 = 3 }
        await imports.beginGarminSetup()
        imports.beginGarminScan(newKey: nil, from: Date(timeIntervalSince1970: 1_700_000_000))
        await imports.batchTask?.value
        imports.confirmBatchImport()
        await imports.batchTask?.value
        #expect(imports.batchSession?.report?.importedCount == 3)
        #expect(imports.batchSession?.report?.untriedCount == 2)
        imports.dismissBatchImport()

        Server.downloadsBeforePause.withLock { $0 = .max }
        await imports.beginGarminSetup()
        imports.beginGarminScan(newKey: nil, from: try #require(imports.garminSetup?.startDate))
        await imports.batchTask?.value
        imports.confirmBatchImport()
        await imports.batchTask?.value
        let ids = appState.workouts.compactMap { $0.importProvenance?.providerActivityID }
        #expect(ids.sorted() == ["1", "2", "3", "4", "9"])
    }

    @Test func testARefusedKeyIsReportedAndAskedForAgain() async throws {
        Server.tokenStatus.withLock { $0 = 401 }
        let appState = makeAppState(MemoryKey("expired"))
        let imports = appState.imports
        await imports.beginGarminSetup()
        imports.beginGarminScan(newKey: nil, from: Date())
        await imports.batchTask?.value
        #expect(Server.keys.withLock { $0 } == ["ApiKey expired"])
        #expect(appState.errorMessage == GarminConnectError.keyRejected.localizedDescription)
        #expect(!imports.isPresentingImportSession)
        #expect(appState.operationState == .idle)

        appState.closeErrorAlert()
        // The saved key can still be removed.
        await imports.beginGarminSetup()
        #expect(imports.garminSetup?.hasKey == true)
        #expect(imports.garminSetup?.isKeyRejected == true)
        await imports.removeGarminKey()
        #expect(imports.garminSetup?.hasKey == false)
        #expect(imports.garminSetup?.isKeyRejected == false)
    }

    @Test func testNoScanStartsWhileTheKeyIsRemoved() async throws {
        let (removals, removed) = AsyncStream.makeStream(of: Void.self)
        let answer = DispatchSemaphore(value: 0)
        let appState = makeAppState(GarminKeyStore(
            hasKey: { true }, load: { "key" }, save: { _ in },
            remove: { removed.yield(); answer.wait() }
        ))
        let imports = appState.imports
        await imports.beginGarminSetup()
        let removal = Task { await imports.removeGarminKey() }
        for await _ in removals { break }
        #expect(imports.isRemovingGarminKey)
        imports.beginGarminScan(newKey: nil, from: Date())
        #expect(imports.garminSetup != nil)
        #expect(imports.batchScan == nil)
        await imports.removeGarminKey() // returns at once
        answer.signal()
        await removal.value
        #expect(!imports.isRemovingGarminKey)
        #expect(imports.garminSetup?.hasKey == false)
    }

    /// A setup that closed and opened again would get the answer of the old
    /// removal.
    @Test(arguments: [false, true]) func testTheSetupStaysOpenWhileTheKeyIsRemoved(removalFails: Bool) async throws {
        let (removals, removed) = AsyncStream.makeStream(of: Void.self)
        let answer = DispatchSemaphore(value: 0)
        let appState = makeAppState(GarminKeyStore(
            hasKey: { true }, load: { "key" }, save: { _ in },
            remove: {
                removed.yield()
                answer.wait()
                if removalFails { throw CocoaError(.fileWriteUnknown) }
            }
        ))
        let imports = appState.imports
        await imports.beginGarminSetup()
        let removal = Task { await imports.removeGarminKey() }
        for await _ in removals { break }
        imports.cancelBatchImport()
        #expect(imports.garminSetup != nil)
        answer.signal()
        await removal.value

        // A failed removal closes the setup itself, to show the error.
        #expect((imports.garminSetup == nil) == removalFails)
        #expect(appState.errors.isEmpty != removalFails)
        if removalFails {
            appState.closeErrorAlert()
            await imports.beginGarminSetup()
            #expect(imports.garminSetup != nil)
        }
        imports.cancelBatchImport()
        #expect(imports.garminSetup == nil)
    }

    @Test func testACancelledImportIsNotAnnouncedAsFailed() {
        var report = WorkoutBatchImportReport()
        report.stopReason = "Reason"
        #expect(WorkoutImportModel.announcement(of: report, name: "Name") == .importFailed(message: "Reason"))
        report.wasCancelled = true
        #expect(WorkoutImportModel.announcement(of: report, name: "Name") == .importCancelled)
        report.importedWorkoutIDs = [UUID()]
        #expect(WorkoutImportModel.announcement(of: report, name: "Name") == .importCompleted(name: "Name"))
    }

    @Test func testAnImportThatEndedEarlySaysWhatIsMissing() {
        var report = WorkoutBatchImportReport()
        report.stopReason = "Reason"
        report.untriedCount = 1
        #expect(BatchImportView.title(of: report) == "Import Failed")
        #expect(BatchImportView.lines(of: report, correctsElevation: false) == [
            "Reason", "1 run was not downloaded. Import again to get it.",
            "Nothing was saved. Your library was left unchanged.",
        ])
        report.importedWorkoutIDs = [UUID()]
        #expect(BatchImportView.title(of: report) == "Imported 1 run")
        #expect(BatchImportView.lines(of: report, correctsElevation: false).count == 2)
    }
}
