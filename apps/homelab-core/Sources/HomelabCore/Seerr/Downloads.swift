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
    public enum Failure: Error { case unauthorized, forbidden, route, invalid, rejected }

    public struct APIKey: Sendable {
        fileprivate let value: String

        public init?(_ input: String) {
            let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard key.hasPrefix("qbt_"), key.utf8.count == 32,
                  key.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
            value = key
        }

        public func save(to store: any TokenStoring) async throws {
            try await store.save(value)
        }

        public static func restore(from store: any TokenStoring) async throws -> Self? {
            guard let saved = await store.token() else { return nil }
            // This slot previously held a WebKit cookie or JSON username/password.
            guard let key = Self(saved) else {
                try await store.clear()
                return nil
            }
            return key
        }
    }

    private let transport: any SeerrHTTPTransport
    private let key: APIKey

    public init(key: APIKey) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 12
        transport = URLSessionSeerrTransport(session: URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil))
        self.key = key
    }

    init(key: APIKey, transport: any SeerrHTTPTransport) {
        self.transport = transport
        self.key = key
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
        var request = URLRequest(url: Self.site.appendingPathComponent("api/v2/" + path))
        request.setValue(key.value, forHTTPHeaderField: "X-API-Key")
        request.setValue(Self.site.absoluteString, forHTTPHeaderField: "Origin")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        let response = try await transport.send(request)
        if (300..<400).contains(response.statusCode) ||
            response.header("Content-Type")?.lowercased().contains("text/html") == true { throw Failure.route }
        switch response.statusCode {
        case 200: return response.data
        case 401: throw Failure.unauthorized
        case 403: throw Failure.forbidden
        default: throw Failure.rejected
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
