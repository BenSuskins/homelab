import Foundation

public struct PlexArrival: Identifiable, Sendable {
    public let server: String
    public let item: Item

    public var id: String { "\(server):\(item.ratingKey)" }

    public var webURL: URL? {
        var url = URLComponents(string: "https://app.plex.tv/desktop/")
        var route = URLComponents()
        route.queryItems = [URLQueryItem(name: "key", value: "/library/metadata/\(item.ratingKey)")]
        url?.percentEncodedFragment = "!/server/\(server)/details?\(route.percentEncodedQuery ?? "")"
        return url?.url
    }

    public struct Item: Decodable, Sendable {
        public let ratingKey: String
        public let title: String
        public let grandparentTitle: String?
        public let parentIndex: Int?
        public let index: Int?
        public let summary: String?
        public let addedAt: TimeInterval
        fileprivate let thumb: String?
        fileprivate let grandparentThumb: String?
    }

    fileprivate let connection: URL
    fileprivate let serverToken: String
}

public struct PlexLibraryClient: Sendable {
    public let clientIdentifier: String
    private let transport: any SeerrHTTPTransport
    private enum Failure: Error { case unavailable }

    public init(clientIdentifier: String) {
        self.clientIdentifier = clientIdentifier
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.httpShouldSetCookies = false
        transport = URLSessionSeerrTransport(service: .plex, session: URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil))
    }

    #if os(iOS)
    public func recent(using token: String) async throws -> [PlexArrival] {
        struct Library: Decodable {
            let server: String
            let items: [PlexArrival.Item]
        }
        guard let backend = await Backend.current() else { throw Failure.unavailable }
        let data = try await fetch(backend.origin.appendingPathComponent("arrivals"), token: token)
        let library = try JSONDecoder().decode(Library.self, from: data)
        return library.items.map {
            PlexArrival(server: library.server, item: $0, connection: backend.origin, serverToken: token)
        }
    }

    func watched(using token: String) async throws -> [RecommendationSeed] {
        guard let backend = await Backend.current() else { throw Failure.unavailable }
        let data = try await fetch(backend.origin.appendingPathComponent("watched"), token: token)
        return try JSONDecoder().decode([RecommendationSeed].self, from: data)
    }
    #else
    private func servers(using token: String) async throws -> [Resource] {
        let url = URL(string: "https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1")!
        let data = try await fetch(url, token: token)
        let resources = try JSONDecoder().decode([Resource].self, from: data)
        return resources.filter { $0.provides.split(separator: ",").contains("server") }
    }

    public func recent(using token: String) async throws -> [PlexArrival] {
        let servers = try await servers(using: token)
        let arrivals = await withTaskGroup(of: [PlexArrival]?.self) { group in
            for server in servers {
                group.addTask { await recent(from: server) }
            }
            var collections: [[PlexArrival]] = []
            for await result in group {
                if let result { collections.append(result) }
            }
            return collections
        }
        guard servers.isEmpty || !arrivals.isEmpty else { throw Failure.unavailable }
        let combined: [PlexArrival] = arrivals.flatMap { $0 }
        let sorted = combined.sorted { first, second in
            if first.item.addedAt == second.item.addedAt {
                return first.id < second.id
            }
            return first.item.addedAt > second.item.addedAt
        }
        return Array(sorted.prefix(24))
    }

    #endif

    public func artwork(for arrival: PlexArrival) async throws -> Data? {
        guard let path = arrival.item.grandparentThumb ?? arrival.item.thumb,
              path.hasPrefix("/library/metadata/"),
              let url = endpoint(path, on: arrival.connection) else { return nil }
        return try await fetch(url, token: arrival.serverToken)
    }

    #if !os(iOS)
    private func recent(from server: Resource) async -> [PlexArrival]? {
        guard let serverToken = server.accessToken else { return nil }
        for candidate in server.connections.sorted(by: { $0.priority < $1.priority }) {
            guard !Task.isCancelled else { return nil }
            guard let url = URL(string: candidate.uri), url.scheme == "https", url.host != nil,
                  url.user == nil, url.password == nil else { continue }
            if let items = try? await recent(on: url, token: serverToken) {
                return items.map { PlexArrival(server: server.clientIdentifier, item: $0, connection: url, serverToken: serverToken) }
            }
        }
        return nil
    }

    private func recent(on connection: URL, token: String) async throws -> [PlexArrival.Item] {
        guard let url = endpoint("/library/sections", on: connection) else { throw Failure.unavailable }
        let data = try await fetch(url, token: token)
        let sections = try JSONDecoder().decode(Envelope<Sections>.self, from: data).MediaContainer.Directory ?? []
        return try await withThrowingTaskGroup(of: [PlexArrival.Item].self) { group in
            for section in sections where section.type == "movie" || section.type == "show" {
                guard let url = endpoint("/library/sections/\(section.key)/all", on: connection, query: [
                    URLQueryItem(name: "type", value: section.type == "movie" ? "1" : "4"),
                    URLQueryItem(name: "sort", value: "addedAt:desc"),
                ]) else { continue }
                group.addTask {
                    let data = try await fetch(url, token: token, limit: 24)
                    return try JSONDecoder().decode(Envelope<Items>.self, from: data).MediaContainer.Metadata ?? []
                }
            }
            var items: [PlexArrival.Item] = []
            for try await section in group { items.append(contentsOf: section) }
            return items
        }
    }

    // Library metadata is scoped to the signed-in Plex user. Never query
    // the admin session history, which includes other household members.
    struct Viewed: Decodable {
        struct Identifier: Decodable { let id: String }
        let Guid: [Identifier]?
        let lastViewedAt: TimeInterval?
        let viewCount: Int?
        let viewedLeafCount: Int?

        func seed(_ type: SeerrMediaType) -> RecommendationSeed? {
            guard (viewCount ?? 0) > 0 || (viewedLeafCount ?? 0) > 0,
                  let guid = Guid?.first(where: { $0.id.hasPrefix("tmdb://") }),
                  let id = Int(guid.id.dropFirst(7)), id > 0 else { return nil }
            return RecommendationSeed(type: type, id: id)
        }
    }

    private struct History: Decodable { let Metadata: [Viewed]? }

    func watched(using token: String) async throws -> [RecommendationSeed] {
        var readings: [(TimeInterval, RecommendationSeed)] = []
        for server in try await servers(using: token) {
            guard let access = server.accessToken else { continue }
            for candidate in server.connections.sorted(by: { $0.priority < $1.priority }) {
                try Task.checkCancellation()
                guard let url = URL(string: candidate.uri), url.scheme == "https", url.host != nil,
                      url.user == nil, url.password == nil,
                      let path = endpoint("/library/sections", on: url),
                      let data = try? await fetch(path, token: access),
                      let sections = try? JSONDecoder().decode(Envelope<Sections>.self, from: data) else { continue }
                for section in sections.MediaContainer.Directory ?? [] where ["movie", "show"].contains(section.type) {
                    try Task.checkCancellation()
                    let type: SeerrMediaType = section.type == "movie" ? .movie : .tv
                    guard let path = endpoint("/library/sections/\(section.key)/all", on: url, query: [
                        URLQueryItem(name: "type", value: type == .movie ? "1" : "2"),
                        URLQueryItem(name: "sort", value: "lastViewedAt:desc"),
                        URLQueryItem(name: "includeGuids", value: "1")
                    ]), let data = try? await fetch(path, token: access, limit: 40),
                    let history = try? JSONDecoder().decode(Envelope<History>.self, from: data) else { continue }
                    for row in history.MediaContainer.Metadata ?? [] {
                        if let seed = row.seed(type) { readings.append((row.lastViewedAt ?? 0, seed)) }
                    }
                }
                break
            }
        }
        return readings.sorted { $0.0 > $1.0 }.map(\.1)
    }

    #endif

    private func endpoint(_ path: String, on connection: URL, query: [URLQueryItem] = []) -> URL? {
        var url = URLComponents(url: connection, resolvingAgainstBaseURL: false)
        url?.path = path
        url?.queryItems = query.isEmpty ? nil : query
        url?.fragment = nil
        return url?.url
    }

    private func fetch(_ url: URL, token: String, limit: Int? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        request.setValue(PlexPINClient.product, forHTTPHeaderField: "X-Plex-Product")
        request.setValue(clientIdentifier, forHTTPHeaderField: "X-Plex-Client-Identifier")
        if let limit {
            request.setValue("0", forHTTPHeaderField: "X-Plex-Container-Start")
            request.setValue(String(limit), forHTTPHeaderField: "X-Plex-Container-Size")
        }
        let response = try await transport.send(request)
        guard response.statusCode == 200 else { throw Failure.unavailable }
        return response.data
    }

    private struct Resource: Decodable {
        let provides: String
        let clientIdentifier: String
        let accessToken: String?
        let connections: [Connection]
    }

    private struct Connection: Decodable {
        let uri: String
        let local: Bool
        let relay: Bool?
        var priority: Int { relay == true ? 2 : local ? 0 : 1 }
    }

    private struct Envelope<Contents: Decodable>: Decodable {
        let MediaContainer: Contents
    }

    private struct Sections: Decodable {
        let Directory: [Section]?
        struct Section: Decodable {
            let key: String
            let type: String
        }
    }

    private struct Items: Decodable {
        let Metadata: [PlexArrival.Item]?
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
