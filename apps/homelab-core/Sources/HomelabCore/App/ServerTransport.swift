import Foundation

public struct ServerResponse: Sendable {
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

public protocol ServerTransport: Sendable {
    func send(_ request: URLRequest) async throws -> ServerResponse
}

/// Relative API operations are always resolved against the signed-in Homelab origin.
public struct HomelabTransport: ServerTransport {
    public enum Service: String, Sendable {
        case seerr, plex, qbittorrent
        /// The server's own operations, which belong to no addon.
        case homelab
    }
    private let service: Service

    public init(service: Service = .seerr) {
        self.service = service
    }

    public func send(_ request: URLRequest) async throws -> ServerResponse {
        guard let backend = await Backend.current() else { throw URLError(.resourceUnavailable) }
        let routed = try backend.routed(request, service: service)
        let (data, response) = try await Backend.network.data(for: routed)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        headers["X-Homelab-Media"] = http.value(forHTTPHeaderField: "X-Homelab-Media")
        return ServerResponse(statusCode: http.statusCode, headers: headers, data: data)
    }
}
