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

    fileprivate let serverToken: String
}

extension HomelabMedia {
    private enum Failure: Error { case unavailable }

    public func recent(using token: String) async throws -> [PlexArrival] {
        struct Library: Decodable {
            let server: String
            let items: [PlexArrival.Item]
        }
        let data = try await fetch("/arrivals", token: token)
        let library = try JSONDecoder().decode(Library.self, from: data)
        return library.items.map {
            PlexArrival(server: library.server, item: $0, serverToken: token)
        }
    }

    func watched(using token: String) async throws -> [RecommendationSeed] {
        let data = try await fetch("/watched", token: token)
        return try JSONDecoder().decode([RecommendationSeed].self, from: data)
    }

    public func artwork(for arrival: PlexArrival) async throws -> Data? {
        guard let path = arrival.item.grandparentThumb ?? arrival.item.thumb,
              path.hasPrefix("/library/metadata/") else { return nil }
        return try await fetch(path, token: arrival.serverToken)
    }

    private func fetch(_ path: String, token: String) async throws -> Data {
        guard let url = URL(string: path) else { throw Failure.unavailable }
        var request = URLRequest(url: url)
        request.setValue(token, forHTTPHeaderField: "X-Homelab-Library")
        request.setValue(clientIdentifier, forHTTPHeaderField: "X-Homelab-Device")
        let response = try await library.send(request)
        guard response.statusCode == 200 else { throw Failure.unavailable }
        return response.data
    }
}
