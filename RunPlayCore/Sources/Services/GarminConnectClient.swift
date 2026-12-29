import Foundation

/// Why Garmin Connect did not answer a request. No case holds the key, the
/// token or a response body, so an error is safe to show and to log.
public enum GarminConnectError: Error, LocalizedError, Equatable, Sendable {
    /// Garmin refused the key: it is wrong, expired or deleted.
    case keyRejected
    case noConnection
    /// Garmin asks for a pause, until this time if it gave one.
    case tooManyRequests(until: Date?)
    /// An answer that the app cannot use, with its HTTP status.
    case unusableAnswer(status: Int)
    case fileTooLarge
    /// The list is longer than the app reads.
    case tooManyRuns(limit: Int)

    public var errorDescription: String? {
        switch self {
        case .keyRejected:
            coreLocalized("Garmin did not accept the API key. It is wrong or has expired. Enter a new key.")
        case .noConnection:
            coreLocalized("Garmin Connect could not be reached. Check your internet connection and try again.")
        case .tooManyRequests(let until?):
            coreLocalized("Garmin received too many requests. Try again after \(until.formatted(date: .abbreviated, time: .shortened)).")
        case .tooManyRequests(nil):
            coreLocalized("Garmin received too many requests. Try again later.")
        case .unusableAnswer(let status):
            coreLocalized("Garmin Connect gave an answer that the app cannot use (HTTP \(status)).")
        case .fileTooLarge:
            coreLocalized("This archive exceeds the maximum supported size.")
        case .tooManyRuns(let limit):
            coreLocalized("Garmin Connect lists more than \(limit) runs since this day, and the app cannot read a longer list. Choose a later day.")
        }
    }

    /// Whether the import ends here, because a later try can get the run.
    ///
    /// The next import starts at the newest saved run. If a passing fault of
    /// the server skipped one run only, that run would be left behind.
    var stopsImport: Bool {
        switch self {
        case .keyRejected, .noConnection, .tooManyRequests: true
        case .unusableAnswer(let status): (500...599).contains(status)
        case .fileTooLarge, .tooManyRuns: false
        }
    }
}

/// One activity of Garmin's list. The names are those of
/// `SummarizedActivityDTO` in Garmin's Swagger page.
struct GarminConnectActivity: Decodable, Hashable, Sendable {
    var activityId: Int64
    var activityName: String?
    /// Milliseconds since 1970.
    var beginTimestamp: Int64?
    /// Seconds, with the pauses.
    var elapsedDuration: Double?
    /// Typed in by hand, so it has no file.
    var manualActivity: Bool?
}

/// Garmin's Personal API, with the key that the user made.
///
/// The key and the bearer token stay in memory. Every request goes over HTTPS
/// to one host, and nothing is cached on disk.
public actor GarminConnectClient {
    static let host = "personal.connectapi.garmin.com"
    /// The page size that Garmin's Swagger page gives as the default.
    static let pageSize = 99

    private let session: URLSession
    private let now: @Sendable () -> Date
    private var key = ""
    private var token: String?
    /// The end of the pause that Garmin asked for.
    private var pausedUntil: Date?

    /// `configuration` and `now` differ only in tests.
    public init(configuration: URLSessionConfiguration = .ephemeral, now: @escaping @Sendable () -> Date = { Date() }) {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        session = URLSession(configuration: configuration, delegate: SameHostRedirects(), delegateQueue: nil)
        self.now = now
    }

    deinit { session.finishTasksAndInvalidate() }

    /// Use this key from now on.
    public func use(key: String) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key != self.key else { return }
        self.key = key
        token = nil
    }

    /// Forget the key and the token.
    public func forgetKey() {
        key = ""
        token = nil
    }

    /// One page of the user's runs from `startDate` (`yyyy-MM-dd`), newest
    /// first. An element that cannot be read is nil.
    func runs(from startDate: String, offset: Int) async throws -> [GarminConnectActivity?] {
        let data = try await get(
            "/activitylist-service/activities/search/activities",
            query: [
                URLQueryItem(name: "start", value: String(offset)),
                URLQueryItem(name: "limit", value: String(Self.pageSize)),
                URLQueryItem(name: "startDate", value: startDate),
                URLQueryItem(name: "activityType", value: "running"),
            ],
            accept: "application/json",
            limit: 50 * 1024 * 1024
        )
        guard let page = try? JSONDecoder().decode([Element].self, from: data) else {
            throw GarminConnectError.unusableAnswer(status: 200)
        }
        return page.map(\.activity)
    }

    /// The ZIP with the original file of one activity, of at most `limit` bytes.
    func originalFile(of activityID: Int64, limit: Int64) async throws -> Data {
        try await get("/download-service/files/activity/\(activityID)", accept: "application/zip, */*", limit: limit)
    }

    private struct Element: Decodable {
        let activity: GarminConnectActivity?
        init(from decoder: any Decoder) { activity = try? GarminConnectActivity(from: decoder) }
    }

    // MARK: - Requests

    /// A GET with the bearer token. A token can end early, so a refused one is
    /// replaced once.
    private func get(_ path: String, query: [URLQueryItem] = [], accept: String, limit: Int64) async throws -> Data {
        func send() async throws -> (status: Int, body: Data) {
            let authorization = try await "Bearer \(bearerToken())" // l10n-exempt: HTTP header
            return try await self.send(request(path, query: query, accept: accept, authorization: authorization), limit: limit)
        }
        let isNewToken = token == nil
        var answer = try await send()
        if answer.status == 401, !isNewToken {
            token = nil
            answer = try await send()
        }
        switch answer.status {
        case 200: return answer.body
        case 401:
            token = nil
            throw GarminConnectError.keyRejected
        default: throw GarminConnectError.unusableAnswer(status: answer.status)
        }
    }

    private func bearerToken() async throws -> String {
        if let token { return token }
        // Such a key cannot stand in a header.
        guard !key.isEmpty, key.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else {
            throw GarminConnectError.keyRejected
        }
        var request = request(
            "/personalapitoken-service/personal-api/personal-api-key/token",
            accept: "*/*", authorization: "ApiKey \(key)" // l10n-exempt: HTTP header
        )
        request.httpMethod = "POST"
        let answer = try await send(request, limit: 64 * 1024)
        switch answer.status {
        case 200: break
        case 400, 401, 403: throw GarminConnectError.keyRejected
        default: throw GarminConnectError.unusableAnswer(status: answer.status)
        }
        // The body is the token itself, a JWT.
        let body = String(decoding: answer.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.wholeMatch(of: /[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]*/) != nil else {
            throw GarminConnectError.unusableAnswer(status: 200)
        }
        token = body
        return body
    }

    private func request(
        _ path: String, query: [URLQueryItem] = [], accept: String, authorization: String
    ) -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.host
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { preconditionFailure("The paths are constants and numbers") }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept") // l10n-exempt: HTTP header
        request.setValue(authorization, forHTTPHeaderField: "Authorization") // l10n-exempt: HTTP header
        return request
    }

    private func send(_ request: URLRequest, limit: Int64) async throws -> (status: Int, body: Data) {
        try Task.checkCancellation()
        if let pausedUntil, pausedUntil > now() { throw GarminConnectError.tooManyRequests(until: pausedUntil) }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 429 {
                bytes.task.cancel()
                pausedUntil = retryDate(of: response)
                throw GarminConnectError.tooManyRequests(until: pausedUntil)
            }
            guard status == 200 else {
                // The body of a refusal is not used.
                bytes.task.cancel()
                return (status, Data())
            }
            var body = Data()
            for try await byte in bytes {
                guard body.count < limit else {
                    bytes.task.cancel()
                    throw GarminConnectError.fileTooLarge
                }
                body.append(byte)
            }
            return (status, body)
        } catch let error as GarminConnectError {
            throw error
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw GarminConnectError.noConnection
        }
    }

    /// `Retry-After` in seconds or as a date.
    private func retryDate(of response: URLResponse) -> Date? {
        guard let value = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let seconds = Int(value), seconds >= 0 { return now().addingTimeInterval(TimeInterval(seconds)) }
        return try? Date(value, strategy: .http)
    }
}

/// Follows a redirect only to the same host over HTTPS, so the key and the
/// token go nowhere else.
private final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        request.url?.scheme == "https" && request.url?.host() == GarminConnectClient.host ? request : nil
    }
}
