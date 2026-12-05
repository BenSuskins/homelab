import Foundation

public enum ArrFailure: LocalizedError, Sendable {
    case invalidConnection
    case titleUnavailable
    case invalidResponse
    case changed
    case http(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidConnection: "Enter an HTTP or HTTPS service URL and API key."
        case .titleUnavailable: "This title is not available on the configured service yet."
        case .invalidResponse: "The media service returned an unexpected response."
        case .changed: "The title settings have changed. Reload and try again."
        case .http(let status): "The media service returned HTTP \(status)."
        }
    }
}

public struct ArrClient: Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case radarr, sonarr

        public var name: String { self == .radarr ? "Radarr" : "Sonarr" }
        fileprivate var collection: String { self == .radarr ? "movie" : "series" }
    }

    public struct Title: Decodable, Equatable, Sendable {
        public let id: Int
        public let tmdbId: Int?
        public let tvdbId: Int?
        public let qualityProfileId: Int
        public let seasons: [Season]?

        public struct Season: Decodable, Equatable, Identifiable, Sendable {
            public let seasonNumber: Int
            public let monitored: Bool
            public var id: Int { seasonNumber }
        }

        public var monitoredSeasons: Set<Int> {
            Set((seasons ?? []).filter(\.monitored).map(\.seasonNumber))
        }
    }

    public enum Search: Equatable, Sendable {
        case movie(Int)
        case season(series: Int, season: Int)
    }

    private let kind: Kind
    private let baseURL: URL
    private let apiKey: String
    private let transport: any SeerrHTTPTransport

    public init(kind: Kind, url: String, apiKey: String, transport: (any SeerrHTTPTransport)? = nil) throws {
        guard let components = URLComponents(string: url),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil, let baseURL = components.url,
              !apiKey.isEmpty, apiKey.rangeOfCharacter(from: .newlines) == nil else {
            throw ArrFailure.invalidConnection
        }
        self.kind = kind
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.transport = transport ?? ArrTransport()
    }

    public func checkConnection() async throws {
        struct SystemStatus: Decodable { let appName: String }
        let data = try await send("system/status")
        let status = try JSONDecoder().decode(SystemStatus.self, from: data)
        guard status.appName.caseInsensitiveCompare(kind.name) == .orderedSame else { throw ArrFailure.invalidResponse }
    }

    public func profiles() async throws -> [SeerrClient.QualityProfile] {
        let data = try await send("qualityprofile")
        return try JSONDecoder().decode([SeerrClient.QualityProfile].self, from: data)
    }

    public func title(externalID: Int?, catalogID: Int) async throws -> Title {
        let field = kind == .radarr ? "tmdbId" : "tvdbId"
        if let externalID {
            do {
                let data = try await send("\(kind.collection)/\(externalID)")
                let title = try JSONDecoder().decode(Title.self, from: data)
                guard title.id == externalID, matches(title, catalogID: catalogID) else { throw ArrFailure.titleUnavailable }
                return title
            } catch ArrFailure.http(404) {
                // Seerr may still hold an ID for a removed and re-added title.
            }
        }
        let data = try await send(kind.collection, query: [URLQueryItem(name: field, value: String(catalogID))])
        let titles = try JSONDecoder().decode([Title].self, from: data).filter { matches($0, catalogID: catalogID) }
        guard titles.count == 1, let title = titles.first else { throw ArrFailure.titleUnavailable }
        return title
    }

    public func save(_ original: Title, profileID: Int, monitored: Set<Int>) async throws -> [Search] {
        let path = "\(kind.collection)/\(original.id)"
        let data = try await send(path)
        let current = try JSONDecoder().decode(Title.self, from: data)
        guard current == original else { throw ArrFailure.changed }
        let qualityChanged = current.qualityProfileId != profileID
        guard qualityChanged || monitored != current.monitoredSeasons else { return [] }
        guard var body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ArrFailure.invalidResponse
        }
        body["qualityProfileId"] = profileID
        if let seasons = body["seasons"] as? [[String: Any]], kind == .sonarr {
            body["seasons"] = seasons.map { season in
                var updated = season
                if let number = season["seasonNumber"] as? Int { updated["monitored"] = monitored.contains(number) }
                return updated
            }
        }
        _ = try await send(path, method: "PUT", body: body)
        if kind == .radarr { return qualityChanged ? [.movie(current.id)] : [] }
        let seasonsToSearch = qualityChanged ? monitored : monitored.subtracting(current.monitoredSeasons)
        return seasonsToSearch.sorted().map { .season(series: current.id, season: $0) }
    }

    public func search(_ search: Search) async throws {
        let body: [String: Any]
        switch search {
        case .movie(let id): body = ["name": "MoviesSearch", "movieIds": [id]]
        case .season(let series, let season):
            body = ["name": "SeasonSearch", "seriesId": series, "seasonNumber": season]
        }
        _ = try await send("command", method: "POST", body: body)
    }

    private func matches(_ title: Title, catalogID: Int) -> Bool {
        (kind == .radarr ? title.tmdbId : title.tvdbId) == catalogID
    }

    private func send(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> Data {
        let endpoint = baseURL.appendingPathComponent("api/v3").appendingPathComponent(path)
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw ArrFailure.invalidConnection }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let response = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else { throw ArrFailure.http(response.statusCode) }
        return response.data
    }
}

private final class ArrTransport: NSObject, URLSessionTaskDelegate, SeerrHTTPTransport {
    func send(_ request: URLRequest) async throws -> SeerrHTTPResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ArrFailure.invalidResponse }
        return SeerrHTTPResponse(statusCode: response.statusCode, headers: [:], data: data)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
