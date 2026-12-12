import Foundation

public struct Torrent: Decodable, Identifiable, Sendable {
    public let hash: String
    public var id: String { hash }
    public let name: String
    public let state: String
    public let progress: Double
    public let dlspeed: Int64
    public let size: Int64
    public let eta: Int
    public let priority: Int

    public var stopped: Bool { state.hasPrefix("paused") || state.hasPrefix("stopped") }
    public var complete: Bool { progress >= 1 }
    public var problem: Bool { ["error", "missingFiles", "stalledDL"].contains(state) }
    public var status: String {
        switch state {
        case "error": "Error"
        case "missingFiles": "Missing files"
        case "stalledDL": "Stalled"
        case "queuedDL", "queuedUP": "Queued"
        case "checkingDL", "checkingUP", "checkingResumeData": "Checking"
        case "metaDL", "forcedMetaDL": "Getting metadata"
        case "moving": "Moving"
        default: stopped ? "Paused" : complete ? "Downloaded" : "Downloading"
        }
    }

    public var detail: String {
        var parts = [status, ByteCountFormatter.string(fromByteCount: size, countStyle: .file)]
        if priority > 0 { parts.append("Queue #\(priority)") }
        if !complete && !stopped {
            parts.append(ByteCountFormatter.string(fromByteCount: dlspeed, countStyle: .file) + "/s")
            if eta > 0 && eta < 8_640_000 {
                parts.append("ETA " + Duration.seconds(eta).formatted(.time(pattern: .hourMinuteSecond)))
            }
        }
        return parts.joined(separator: " · ")
    }

    public func libraryStatus(in requests: [SeerrRequest]) -> String? {
        for request in requests {
            let queue = request.is4k == true ? request.media?.downloadStatus4k : request.media?.downloadStatus
            guard let item = queue?.first(where: { $0.downloadId?.lowercased() == hash.lowercased() }) else { continue }
            if item.status?.lowercased() == "failed" { return "Seerr reported a failure" }
            if request.availabilityStatus == 5 { return "Available in library" }
            if item.status?.lowercased() == "completed" { return "Waiting for library import" }
            return request.transfer?.stage.rawValue
        }
        return nil
    }
}

public actor DownloadClient {
    public static let site = URL(string: "https://qbittorrent.suskins.co.uk")!
    public enum Action: Sendable { case pause, resume, retry, remove, deleteFiles }
    public enum Failure: Error { case signIn, route, invalid, rejected, expired }

    public struct Credentials: Codable, Sendable {
        fileprivate let username: String
        fileprivate let password: String

        public init(username: String, password: String) {
            self.username = username
            self.password = password
        }

        public func save(to store: any TokenStoring) async throws {
            try await store.save(String(decoding: JSONEncoder().encode(self), as: UTF8.self))
        }

        public static func restore(from store: any TokenStoring) async throws -> Self? {
            guard let saved = await store.token() else { return nil }
            // Discard the old WebKit session, which included a broader Authelia cookie.
            guard let value = try? JSONDecoder().decode(Self.self, from: Data(saved.utf8)) else {
                try await store.clear()
                return nil
            }
            return value
        }

        fileprivate var form: String {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed)! }
            return "username=\(encode(username))&password=\(encode(password))"
        }
    }

    private let transport: any SeerrHTTPTransport
    private let credentials: Credentials
    private var cookie: String?

    public init(credentials: Credentials) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 12
        transport = URLSessionSeerrTransport(session: URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil))
        self.credentials = credentials
    }

    init(credentials: Credentials, transport: any SeerrHTTPTransport) {
        self.transport = transport
        self.credentials = credentials
    }

    private func login() async throws {
        let response = try await send("auth/login", body: credentials.form, session: nil)
        guard response.statusCode == 200,
              let header = response.header("Set-Cookie"),
              let session = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: Self.site)
                .first(where: {
                    $0.domain == Self.site.host && !$0.value.isEmpty &&
                    ($0.name == "SID" || $0.name.range(of: "^QBT_SID_[0-9]+$", options: .regularExpression) != nil)
                }) else { throw Failure.signIn }
        cookie = "\(session.name)=\(session.value)"
    }

    public func list() async throws -> [Torrent] {
        let data = try await call("torrents/info")
        return try JSONDecoder().decode([Torrent].self, from: data).sorted {
            if $0.complete != $1.complete { return !$0.complete }
            return ($0.priority, $0.name) < ($1.priority, $1.name)
        }
    }

    public func perform(_ action: Action, on item: Torrent) async throws {
        // qBittorrent accepts "all" and pipe-separated targets. Only allow one info hash.
        guard [40, 64].contains(item.hash.utf8.count), item.hash.allSatisfy(\.isHexDigit) else { throw Failure.invalid }
        var body = "hashes=" + item.hash
        let operation: String
        switch action {
        case .pause, .resume:
            let version = try await call("app/version")
            guard let major = Int(String(decoding: version, as: UTF8.self).drop(while: { $0 == "v" }).prefix(while: \.isNumber)) else {
                throw Failure.invalid
            }
            operation = action == .pause ? (major >= 5 ? "stop" : "pause") : (major >= 5 ? "start" : "resume")
        case .retry:
            operation = item.state == "stalledDL" ? "reannounce" : "recheck"
        case .remove, .deleteFiles:
            operation = "delete"
            body += "&deleteFiles=" + (action == .deleteFiles ? "true" : "false")
        }
        _ = try await call("torrents/" + operation, body: body)
    }

    private func call(_ path: String, body: String? = nil) async throws -> Data {
        if cookie == nil { try await login() }
        var response = try await send(path, body: body, session: cookie)
        if [401, 403].contains(response.statusCode) {
            cookie = nil
            // Retry only reads. Never repeat a potentially destructive POST.
            guard body == nil else { throw Failure.expired }
            try await login()
            response = try await send(path, body: nil, session: cookie)
            if [401, 403].contains(response.statusCode) { throw Failure.signIn }
        }
        guard response.statusCode == 200 else { throw Failure.rejected }
        return response.data
    }

    private func send(_ path: String, body: String?, session: String?) async throws -> SeerrHTTPResponse {
        var request = URLRequest(url: Self.site.appendingPathComponent("api/v2/" + path))
        request.setValue(session, forHTTPHeaderField: "Cookie")
        request.setValue(Self.site.absoluteString, forHTTPHeaderField: "Origin")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        let response = try await transport.send(request)
        if (300..<400).contains(response.statusCode) ||
            response.header("Content-Type")?.lowercased().contains("text/html") == true { throw Failure.route }
        return response
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
