import Foundation

/// One row of the Home feed. The server words the status, so a new source needs no app change.
public struct ActivityEntry: Decodable, Identifiable, Sendable, Equatable {
    public let id: String
    public let time: Date
    public let title: String
    public let detail: String?
    public let source: String
    public let status: AddonComponent
}

public struct ActivityFeed: Decodable, Sendable, Equatable {
    public let entries: [ActivityEntry]
    /// Sources that did not answer. The entries hold what the others returned.
    public let failed: [String]
}

public enum ActivitySourceID {
    public static let workflows = "github"
    public static let mediaRequests = "seerr"

    static func label(for source: String) -> String {
        switch source {
        case workflows: "workflow runs"
        case mediaRequests: "media requests"
        default: source
        }
    }
}

public protocol ActivityProviding: Sendable {
    func activity() async throws -> ActivityFeed
}

/// Reads the feed as the signed-in person, adding their Seerr session when they have one.
public struct HomelabActivity: ActivityProviding {
    private let transport: any ServerTransport
    private let mediaTokens: any TokenStoring

    public init(
        transport: any ServerTransport = HomelabTransport(service: .homelab),
        mediaTokens: any TokenStoring
    ) {
        self.transport = transport
        self.mediaTokens = mediaTokens
    }

    public func activity() async throws -> ActivityFeed {
        guard let url = URL(string: "/activity") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        let token = await mediaTokens.token()
        request.setValue(token, forHTTPHeaderField: "X-Homelab-Media")
        let response = try await transport.send(request)
        // Someone who signed out of Seerr during the read must stay signed out.
        if let renewed = response.header("X-Homelab-Media"), !renewed.isEmpty, renewed != token,
           token != nil, await mediaTokens.token() == token {
            try? await mediaTokens.save(renewed)
        }
        guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONCoding.decoder.decode(ActivityFeed.self, from: response.data)
    }
}
