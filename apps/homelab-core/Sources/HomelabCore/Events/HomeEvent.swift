import Foundation

/// One row of the Home feed. The server supplies the wording, icon and colour,
/// so a new kind of event needs no app update.
public struct HomeEvent: Decodable, Identifiable, Sendable, Equatable {
    public let id: String
    public let time: Date
    public let symbol: String
    public let title: String
    public let detail: String?
    public let status: AddonComponent
}

public struct HomeEventPage: Decodable, Sendable, Equatable {
    public let events: [HomeEvent]
    /// Fetches the page after this one. Nil on the last page.
    public let next: String?
}

public protocol HomeEventProviding: Sendable {
    /// Returns the newest events, or the ones that follow the given cursor.
    func events(before cursor: String?) async throws -> HomeEventPage
}

public struct HomelabEvents: HomeEventProviding {
    private let transport: any ServerTransport

    public init(transport: any ServerTransport = HomelabTransport(service: .homelab)) {
        self.transport = transport
    }

    public func events(before cursor: String?) async throws -> HomeEventPage {
        var components = URLComponents()
        components.path = "/events"
        if let cursor { components.queryItems = [URLQueryItem(name: "before", value: cursor)] }
        guard let url = components.url else { throw URLError(.badURL) }
        let response = try await transport.send(URLRequest(url: url))
        guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONCoding.decoder.decode(HomeEventPage.self, from: response.data)
    }
}
