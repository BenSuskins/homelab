import Foundation

public enum SeerrMediaType: String, Codable, Hashable, Sendable {
    case movie
    case tv
    case person
}

public enum SeerrMediaTypeFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case all
    case movie
    case tv

    public var label: String {
        switch self {
        case .all: "All"
        case .movie: "Movies"
        case .tv: "TV"
        }
    }
}

public enum SeerrRequestStatusFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case all
    case pending
    case processing
    case ready
    case issues

    public var label: String {
        switch self {
        case .all: "All"
        case .pending: "Pending"
        case .processing: "Processing"
        case .ready: "Ready"
        case .issues: "Issues"
        }
    }

    fileprivate var apiValue: String {
        switch self {
        case .all, .issues: "all"
        case .pending: "pending"
        case .processing: "processing"
        case .ready: "available"
        }
    }

    public func includes(_ request: SeerrRequest) -> Bool {
        switch self {
        case .issues: request.needsAttention
        case .all, .pending, .processing, .ready: true
        }
    }
}

public struct SeerrGenre: Decodable, Hashable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let backdrops: [String]
}

public enum SeerrMediaAvailability: Int, Sendable {
    case queued = 2
    case downloading = 3
    case partlyAvailable = 4
    case available = 5
    case blocklisted = 6
    case deleted = 7

    public static func label(for status: Int?) -> String {
        guard let status, let availability = SeerrMediaAvailability(rawValue: status) else {
            return "Availability unknown"
        }
        return switch availability {
        case .queued: "Queued"
        case .downloading: "Downloading"
        case .partlyAvailable: "Partly available"
        case .available: "Available"
        case .blocklisted: "Blocklisted"
        case .deleted: "Deleted"
        }
    }
}

public enum SeerrSeasonSelection: Sendable, Equatable {
    case all
    case selected([Int])
}

public enum SeerrFailure: Error, Equatable, Sendable {
    case signedOut
    case transport(String)
    case rejected(status: Int, message: String)
    case malformedResponse(String)

    public var displayMessage: String {
        switch self {
        case .signedOut: "Sign in to Seerr to continue"
        case .transport: "Seerr is unavailable. Check your network or Tailscale connection."
        case .rejected(let status, let message): message.isEmpty ? "Seerr returned HTTP \(status)" : message
        case .malformedResponse: "Seerr returned an unexpected response"
        }
    }
}

public struct SeerrHTTPResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let data: Data

    public init(statusCode: Int, headers: [String: String], data: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.data = data
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

public protocol SeerrHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> SeerrHTTPResponse
}

/// URLSession transport with automatic cookie handling disabled. Seerr's
/// session is held only by the injected token store, which is Keychain-backed
/// in the app.
public struct URLSessionSeerrTransport: SeerrHTTPTransport {
    private let session: URLSession
    private let feature: DiagnosticFeature

    public init(session: URLSession? = nil, feature: DiagnosticFeature = .seerr) {
        self.session = session ?? Self.makeSession()
        self.feature = feature
    }

    public func send(_ request: URLRequest) async throws -> SeerrHTTPResponse {
        let started = Date()
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch {
            Diagnostics.shared.failure(feature, .request, error: error)
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            Diagnostics.shared.record(DiagnosticEvent(feature: feature, operation: .request, outcome: .decoding))
            throw SeerrFailure.malformedResponse("Response was not HTTP")
        }
        if !(200..<300).contains(http.statusCode) {
            Diagnostics.shared.record(DiagnosticEvent(feature: feature, operation: .request, outcome: .http, status: http.statusCode, durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000)))
        }
        let headers = http.allHeaderFields.reduce(into: [String: String]()) { result, field in
            result[String(describing: field.key)] = String(describing: field.value)
        }
        return SeerrHTTPResponse(statusCode: http.statusCode, headers: headers, data: data)
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 15
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }
}

public struct SeerrSearchResult: Decodable, Identifiable, Sendable, Equatable {
    public let id: Int
    public let mediaType: SeerrMediaType
    public let title: String
    public let overview: String?
    public let posterPath: String?
    public let releaseDate: String?
    public let mediaStatus: Int?
    public let hasRequest: Bool
    let voteAverage: Double?
    let voteCount: Int?
    let status4k: Int?
    public let requestStatus: Int?
    public var stableID: String { "\(mediaType.rawValue)-\(id)" }

    enum CodingKeys: String, CodingKey {
        case id, mediaType, title, name, overview, posterPath, releaseDate, firstAirDate, mediaInfo
        case voteAverage, voteCount
    }

    fileprivate static let discoveryMediaType = CodingUserInfoKey(rawValue: "seerr.discoveryMediaType")!

    public init(id: Int, mediaType: SeerrMediaType, title: String, overview: String? = nil,
                posterPath: String? = nil, releaseDate: String? = nil,
                mediaStatus: Int? = nil, hasRequest: Bool = false, requestStatus: Int? = nil) {
        self.id = id
        self.mediaType = mediaType
        self.title = title
        self.overview = overview
        self.posterPath = posterPath
        self.releaseDate = releaseDate
        self.mediaStatus = mediaStatus
        self.hasRequest = hasRequest
        self.requestStatus = requestStatus
        voteAverage = nil
        voteCount = nil
        status4k = nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        if let discoveryType = decoder.userInfo[Self.discoveryMediaType] as? SeerrMediaType {
            mediaType = discoveryType
        } else {
            mediaType = try container.decode(SeerrMediaType.self, forKey: .mediaType)
        }
        title = try container.decodeIfPresent(String.self, forKey: .title)
            ?? container.decodeIfPresent(String.self, forKey: .name)
            ?? "Unknown title"
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        releaseDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
            ?? container.decodeIfPresent(String.self, forKey: .firstAirDate)

        voteAverage = try? container.decode(Double.self, forKey: .voteAverage)
        voteCount = try? container.decode(Int.self, forKey: .voteCount)
        if let info = try container.decodeIfPresent(SearchMediaInfo.self, forKey: .mediaInfo) {
            status4k = info.status4k
            mediaStatus = info.status
            hasRequest = !(info.requests ?? []).isEmpty
            let statuses = Set((info.requests ?? []).compactMap(\.status))
            requestStatus = [1, 2, 5, 4, 3].first(where: statuses.contains)
        } else {
            status4k = nil
            mediaStatus = nil
            hasRequest = false
            requestStatus = nil
        }
    }
}

private struct SearchMediaInfo: Decodable {
    let status4k: Int?
    let status: Int?
    let requests: [SearchRequestInfo]?
}

private struct SearchRequestInfo: Decodable { let status: Int? }

public struct SeerrSeason: Decodable, Identifiable, Sendable, Equatable {
    public let seasonNumber: Int
    public let name: String?
    public let episodeCount: Int?
    public var id: Int { seasonNumber }
}

public struct SeerrCastMember: Decodable, Sendable, Equatable {
    public let name: String
    public let character: String?
    public let profilePath: String?
}

public struct SeerrDiscoveryPage: Decodable, Sendable {
    public let results: [SeerrSearchResult]
    public let totalPages: Int?
}

public struct SeerrMediaDetails: Decodable, Sendable, Equatable {
    public let id: Int
    public let title: String
    public let overview: String?
    public let posterPath: String?
    public let releaseDate: String?
    public let seasons: [SeerrSeason]?
    public let mediaInfo: SeerrRequest.RequestMedia?
    public let tvdbId: Int?

    public let backdropPath: String?
    public let runtime: Int?
    public let episodeRunTime: [Int]
    public let genres: [String]
    public let cast: [SeerrCastMember]

    enum CodingKeys: String, CodingKey {
        case id, title, name, overview, posterPath, releaseDate, firstAirDate, seasons
        case backdropPath, runtime, episodeRunTime, genres, credits, mediaInfo, externalIds
    }

    private struct ExternalIDs: Decodable { let tvdbId: Int? }
    private struct Genre: Decodable { let name: String }
    private struct Credits: Decodable { let cast: [SeerrCastMember]? }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title)
            ?? container.decode(String.self, forKey: .name)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        releaseDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
            ?? container.decodeIfPresent(String.self, forKey: .firstAirDate)
        seasons = try container.decodeIfPresent([SeerrSeason].self, forKey: .seasons)
        mediaInfo = try container.decodeIfPresent(SeerrRequest.RequestMedia.self, forKey: .mediaInfo)
        tvdbId = try container.decodeIfPresent(ExternalIDs.self, forKey: .externalIds)?.tvdbId
        backdropPath = try container.decodeIfPresent(String.self, forKey: .backdropPath)
        runtime = try container.decodeIfPresent(Int.self, forKey: .runtime)
        episodeRunTime = try container.decodeIfPresent([Int].self, forKey: .episodeRunTime) ?? []
        genres = try container.decodeIfPresent([Genre].self, forKey: .genres)?.map(\.name) ?? []
        cast = try container.decodeIfPresent(Credits.self, forKey: .credits)?.cast ?? []
    }
}

public struct SeerrRequest: Decodable, Identifiable, Sendable, Equatable {
    public let id: Int
    public let status: Int
    public let media: RequestMedia?
    public let type: SeerrMediaType?
    public let is4k: Bool?
    public let seasons: [SeerrSeason]?
    public let serverId: Int?
    public let profileId: Int?
    public let rootFolder: String?
    public let languageProfileId: Int?
    public let tags: [Int]?
    public let requestedBy: Owner?

    public struct Owner: Decodable, Sendable, Equatable {
        public let id: Int
    }

    public struct RequestMedia: Decodable, Sendable, Equatable {
        public let id: Int?
        public let tvdbId: Int?
        public let status4k: Int?
        public let downloadStatus: [QueueItem]?
        public let downloadStatus4k: [QueueItem]?
        public let serviceId: Int?
        public let serviceId4k: Int?
        public let externalServiceId: Int?
        public let externalServiceId4k: Int?

        public func status(is4k: Bool) -> Int? { is4k ? status4k : status }
        public func serverID(is4k: Bool) -> Int? { is4k ? serviceId4k : serviceId }
        public func externalID(is4k: Bool) -> Int? { is4k ? externalServiceId4k : externalServiceId }

        public let tmdbId: Int?
        public let mediaType: SeerrMediaType?
        public let status: Int?
        public let requests: [RequestSummary]?
        public let title: String?
        public let name: String?

        public var displayTitle: String { title ?? name ?? "Media request" }
    }

    public struct RequestSummary: Decodable, Sendable, Equatable {
        public let id: Int?
        public let is4k: Bool?
        public let status: Int?
    }

}

public struct SeerrClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://seerr.suskins.co.uk")!

    private let baseURL: URL
    private let transport: any SeerrHTTPTransport
    private let tokens: any TokenStoring

    public init(
        baseURL: URL = SeerrClient.defaultBaseURL,
        transport: any SeerrHTTPTransport = URLSessionSeerrTransport(),
        tokens: any TokenStoring
    ) {
        self.baseURL = baseURL
        self.transport = transport
        self.tokens = tokens
    }

    public func hasSession() async -> Bool { await tokens.token() != nil }

    public func login(plexToken: String) async throws(SeerrFailure) {
        let response = try await send(path: "auth/plex", method: "POST", body: ["authToken": plexToken], authenticated: false)
        guard (200..<300).contains(response.statusCode) else { throw failure(for: response) }
        guard let cookie = response.header("Set-Cookie"),
              let sessionValue = Self.sessionValue(from: cookie) else {
            throw .malformedResponse("Seerr did not issue a session cookie")
        }
        do { try await tokens.save(sessionValue) }
        catch { throw .malformedResponse("Could not store the Seerr session") }
    }

    public func signOut() async throws(SeerrFailure) {
        let response = try await send(path: "auth/logout", method: "POST", body: [:], authenticated: true)
        guard (200..<300).contains(response.statusCode) else { throw failure(for: response) }
        do { try await tokens.clear() }
        catch { throw .malformedResponse("Could not clear the Seerr session") }
    }

    public func search(_ query: String) async throws(SeerrFailure) -> [SeerrSearchResult] {
        let data = try await get("search", query: [URLQueryItem(name: "query", value: query)])
        do {
            let payload = try JSONDecoder().decode(SearchPayload.self, from: data)
            return payload.results.filter { $0.mediaType == .movie || $0.mediaType == .tv }
        } catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .seerr, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
    }

    public func popular(_ mediaType: SeerrMediaType) async throws(SeerrFailure) -> [SeerrSearchResult] {
        try await popularPage(mediaType, page: 1).results
    }

    public func popularPage(_ mediaType: SeerrMediaType, page: Int) async throws(SeerrFailure) -> SeerrDiscoveryPage {
        let path: String
        switch mediaType {
        case .movie: path = "discover/movies"
        case .tv: path = "discover/tv"
        case .person: throw .malformedResponse("People are not supported in discovery")
        }

        let data = try await get(path, query: [URLQueryItem(name: "page", value: String(page))])
        let decoder = JSONDecoder()
        decoder.userInfo[SeerrSearchResult.discoveryMediaType] = mediaType
        do { return try decoder.decode(SeerrDiscoveryPage.self, from: data) }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .seerr, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
    }

    public func trendingPage(_ mediaType: SeerrMediaType, page: Int, timeWindow: String = "week") async throws(SeerrFailure) -> SeerrDiscoveryPage {
        guard mediaType == .movie || mediaType == .tv else { throw .malformedResponse("People are not supported in trending") }
        let data = try await get("discover/trending", query: [
            URLQueryItem(name: "mediaType", value: mediaType.rawValue),
            URLQueryItem(name: "timeWindow", value: timeWindow),
            URLQueryItem(name: "page", value: String(page)),
        ])
        return try decodeDiscoveryPage(data, mediaType: mediaType)
    }

    public func upcomingPage(_ mediaType: SeerrMediaType, page: Int) async throws(SeerrFailure) -> SeerrDiscoveryPage {
        let route: String
        switch mediaType {
        case .movie: route = "discover/movies/upcoming"
        case .tv: route = "discover/tv/upcoming"
        case .person: throw .malformedResponse("People are not supported in upcoming discovery")
        }
        let data = try await get(route, query: [URLQueryItem(name: "page", value: String(page))])
        return try decodeDiscoveryPage(data, mediaType: mediaType)
    }

    public func genres(_ mediaType: SeerrMediaType) async throws(SeerrFailure) -> [SeerrGenre] {
        let path: String
        switch mediaType {
        case .movie: path = "discover/genreslider/movie"
        case .tv: path = "discover/genreslider/tv"
        case .person: throw .malformedResponse("People do not have genres")
        }
        return try await decode(path, as: [SeerrGenre].self)
    }

    public func genrePage(_ mediaType: SeerrMediaType, genreID: Int, page: Int) async throws(SeerrFailure) -> SeerrDiscoveryPage {
        let path: String
        switch mediaType {
        case .movie: path = "discover/movies/genre/\(genreID)"
        case .tv: path = "discover/tv/genre/\(genreID)"
        case .person: throw .malformedResponse("People do not have genre discovery")
        }
        let data = try await get(path, query: [URLQueryItem(name: "page", value: String(page))])
        return try decodeDiscoveryPage(data, mediaType: mediaType)
    }

    func recommendations(for type: SeerrMediaType, id: Int) async throws -> [SeerrSearchResult] {
        guard type != .person else { return [] }
        let data = try await get("\(type.rawValue)/\(id)/recommendations", query: [URLQueryItem(name: "page", value: "1")])
        return try decodeDiscoveryPage(data, mediaType: type).results
    }

    private func decodeDiscoveryPage(_ data: Data, mediaType: SeerrMediaType) throws(SeerrFailure) -> SeerrDiscoveryPage {
        let decoder = JSONDecoder()
        decoder.userInfo[SeerrSearchResult.discoveryMediaType] = mediaType
        do { return try decoder.decode(SeerrDiscoveryPage.self, from: data) }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .seerr, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
    }

    public func details(for result: SeerrSearchResult) async throws(SeerrFailure) -> SeerrMediaDetails {
        try await details(for: result.mediaType, id: result.id)
    }

    public func details(for mediaType: SeerrMediaType, id: Int) async throws(SeerrFailure) -> SeerrMediaDetails {
        guard mediaType == .movie || mediaType == .tv else { throw .malformedResponse("People do not have media details") }
        let data = try await get("\(mediaType.rawValue)/\(id)")
        do { return try JSONDecoder().decode(SeerrMediaDetails.self, from: data) }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .seerr, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
    }

    public func viewer() async throws(SeerrFailure) -> Viewer {
        try await decode("auth/me", as: Viewer.self)
    }

    public func requests() async throws(SeerrFailure) -> [SeerrRequest] {
        let user = try await viewer()
        return try await requestPage(viewer: user).results
    }

    public func requestPage(
        viewer: Viewer,
        all: Bool = false,
        offset: Int = 0,
        status: SeerrRequestStatusFilter = .all,
        mediaType: SeerrMediaTypeFilter = .all
    ) async throws(SeerrFailure) -> RequestPage {
        guard !all || viewer.canManageRequests else {
            throw .rejected(status: 403, message: "Your Seerr account cannot manage all requests.")
        }
        var query = [
            URLQueryItem(name: "take", value: "100"),
            URLQueryItem(name: "filter", value: status.apiValue),
            URLQueryItem(name: "mediaType", value: mediaType.rawValue),
            URLQueryItem(name: "sort", value: "added"),
            URLQueryItem(name: "sortDirection", value: "desc"),
        ]
        if offset > 0 { query.append(URLQueryItem(name: "skip", value: String(offset))) }
        if !all { query.append(URLQueryItem(name: "requestedBy", value: String(viewer.id))) }
        return try await decode("request", query: query, as: RequestPage.self)
    }

    public func request(id: Int) async throws(SeerrFailure) -> SeerrRequest {
        try await decode("request/\(id)", as: SeerrRequest.self)
    }

    public func services(for type: SeerrMediaType) async throws(SeerrFailure) -> [Service] {
        try await decode(servicePath(type), as: [Service].self)
    }

    public func profiles(for type: SeerrMediaType, serverID: Int) async throws(SeerrFailure) -> [QualityProfile] {
        try await decode("\(servicePath(type))/\(serverID)", as: ServiceDetails.self).profiles
    }

    public func updateRequest(_ current: SeerrRequest, profileID: Int?, seasons: [Int]?) async throws(SeerrFailure) -> SeerrRequest {
        var body: [String: Any] = [:]
        body["serverId"] = current.serverId
        body["profileId"] = profileID.map { $0 as Any } ?? NSNull()
        body["rootFolder"] = current.rootFolder
        body["languageProfileId"] = current.languageProfileId
        body["tags"] = current.tags
        body["seasons"] = seasons
        let data = try await mutate("request/\(current.id)", method: "PUT", body: body)
        do { return try JSONDecoder().decode(SeerrRequest.self, from: data) }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .seerr, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
    }

    public func deleteRequest(id: Int) async throws(SeerrFailure) {
        _ = try await mutate("request/\(id)", method: "DELETE", preserveSessionOnUnauthorized: true)
    }

    public func clearMediaRecord(id: Int) async throws(SeerrFailure) {
        _ = try await mutate("media/\(id)", method: "DELETE")
    }

    public func removeMediaFiles(id: Int, is4k: Bool) async throws(SeerrFailure) {
        _ = try await mutate("media/\(id)/file", method: "DELETE", query: [
            URLQueryItem(name: "is4k", value: String(is4k)),
        ])
    }

    public func deleteMedia(id: Int, fileCopies: [Bool]) async throws(SeerrFailure) {
        for is4k in fileCopies {
            try await removeMediaFiles(id: id, is4k: is4k)
        }
        try await clearMediaRecord(id: id)
    }

    private func servicePath(_ type: SeerrMediaType) throws(SeerrFailure) -> String {
        switch type {
        case .movie: "service/radarr"
        case .tv: "service/sonarr"
        case .person: throw .malformedResponse("People have no media service")
        }
    }

    private func decode<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as type: T.Type) async throws(SeerrFailure) -> T {
        let data = try await get(path, query: query)
        do { return try JSONDecoder().decode(type, from: data) }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .seerr, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
    }

    private func mutate(
        _ path: String, method: String, body: [String: Any]? = nil, query: [URLQueryItem] = [],
        preserveSessionOnUnauthorized: Bool = false
    ) async throws(SeerrFailure) -> Data {
        var components = URLComponents(url: apiURL(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw .malformedResponse("Could not build request URL") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            do { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
            catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .seerr, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let response = try await send(request, authenticated: true, preserveSessionOnUnauthorized: preserveSessionOnUnauthorized)
        guard (200..<300).contains(response.statusCode), response.statusCode != 202 else {
            throw failure(for: response)
        }
        return response.data
    }

    public func request(
        _ result: SeerrSearchResult,
        seasons: SeerrSeasonSelection? = nil,
        profileID: Int? = nil
    ) async throws(SeerrFailure) -> SeerrRequest {
        guard result.mediaType != .person else { throw .malformedResponse("People cannot be requested") }
        var fields: [String: Any] = ["mediaType": result.mediaType.rawValue, "mediaId": result.id]
        if let profileID { fields["profileId"] = profileID }
        if result.mediaType == .tv {
            switch seasons ?? .all {
            case .all: fields["seasons"] = "all"
            case .selected(let values): fields["seasons"] = values
            }
        }
        let data: Data
        do { data = try JSONSerialization.data(withJSONObject: fields) }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .seerr, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
        var request = URLRequest(url: apiURL("request"))
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let response = try await send(request, authenticated: true)
        guard (200..<300).contains(response.statusCode) else { throw failure(for: response) }
        do { return try JSONDecoder().decode(SeerrRequest.self, from: response.data) }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .seerr, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
    }

    public func posterURL(path: String, size: String = "w342") -> URL? {
        guard path.hasPrefix("/"), !path.contains("..") else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(path)")
    }

    private func get(_ path: String, query: [URLQueryItem] = []) async throws(SeerrFailure) -> Data {
        var components = URLComponents(url: apiURL(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw .malformedResponse("Could not build request URL") }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let response = try await send(request, authenticated: true)
        guard (200..<300).contains(response.statusCode) else { throw failure(for: response) }
        return response.data
    }

    private func send(
        path: String,
        method: String,
        body fields: [String: String],
        authenticated: Bool
    ) async throws(SeerrFailure) -> SeerrHTTPResponse {
        let data: Data
        do { data = try JSONSerialization.data(withJSONObject: fields) }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .seerr, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
        var request = URLRequest(url: apiURL(path))
        request.httpMethod = method
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(request, authenticated: authenticated)
    }

    private func send(_ original: URLRequest, authenticated: Bool, preserveSessionOnUnauthorized: Bool = false) async throws(SeerrFailure) -> SeerrHTTPResponse {
        var request = original
        if authenticated {
            guard let token = await tokens.token() else { throw .signedOut }
            request.setValue("connect.sid=\(token)", forHTTPHeaderField: "Cookie")
        }
        let response: SeerrHTTPResponse
        do { response = try await transport.send(request) }
        catch let failure as SeerrFailure { throw failure }
        catch { throw .transport((error as NSError).localizedDescription) }
        if response.statusCode == 401 {
            // Seerr also uses 401 for an authenticated user without delete permission.
            let deniedDelete = preserveSessionOnUnauthorized
                && failure(for: response).displayMessage == "You do not have permission to delete this request."
            if !deniedDelete {
                try? await tokens.clear()
                throw .signedOut
            }
        }
        if authenticated,
           let cookie = response.header("Set-Cookie"),
           let sessionValue = Self.sessionValue(from: cookie) {
            do { try await tokens.save(sessionValue) }
            catch { throw .malformedResponse("Could not update the Seerr session") }
        }
        return response
    }

    private func apiURL(_ path: String) -> URL {
        baseURL.appendingPathComponent("api/v1").appendingPathComponent(path)
    }

    private func failure(for response: SeerrHTTPResponse) -> SeerrFailure {
        let message = (try? JSONDecoder().decode(ErrorPayload.self, from: response.data).message) ?? ""
        return .rejected(status: response.statusCode, message: message)
    }

    private static func sessionValue(from header: String) -> String? {
        guard let pair = header.split(separator: ";", maxSplits: 1).first else { return nil }
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "connect.sid", !parts[1].isEmpty else { return nil }
        return String(parts[1])
    }

    private struct SearchPayload: Decodable { let results: [SeerrSearchResult] }
    public struct RequestPage: Decodable, Sendable {
        public let results: [SeerrRequest]
        public let pageInfo: PageInfo?

        public struct PageInfo: Decodable, Sendable {
            public let results: Int
        }
    }

    public struct Viewer: Decodable, Sendable {
        public let id: Int
        public let permissions: Int?

        private var flags: Int { permissions ?? 0 }
        public var canDeleteMediaFiles: Bool { flags & 2 != 0 }
        public var canManageRequests: Bool { flags & (2 | 16) != 0 }
        public var canRequestAdvanced: Bool { canManageRequests || flags & 8192 != 0 }
    }

    public struct Service: Decodable, Identifiable, Hashable, Sendable {
        public let id: Int
        public let name: String
        public let is4k: Bool
        public let isDefault: Bool
        public let activeProfileId: Int?
    }

    public struct QualityProfile: Decodable, Identifiable, Sendable {
        public let id: Int
        public let name: String
    }

    private struct ServiceDetails: Decodable { let profiles: [QualityProfile] }
    private struct ErrorPayload: Decodable { let message: String? }
}

