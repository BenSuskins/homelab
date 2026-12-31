import Foundation

public struct LibraryPage: Decodable, Sendable {
    public let arrivals: [LibraryArrival]
    public let empty: String
}

public struct LibraryArrival: Decodable, Identifiable, Sendable {
    public struct Detail: Decodable, Sendable {
        /// Names the episode, for an arrival that is one.
        public let caption: String?
        public let overview: String?
        public let link: ScreenLink
    }

    public let id, title: String
    public let subtitle: String?
    /// Finds the title in the catalogue.
    public let match: String?
    public let detail: Detail
    let artwork: String?
}

public struct SignInPrompt: Decodable, Sendable {
    public let title, symbol, message, button: String
}

/// A sign-in to approve in the browser.
public struct SignInGrant: Decodable, Identifiable, Sendable {
    public let id: Int
    public let waiting: String
    public let link: ScreenLink
    let expired: String
    let expires: TimeInterval
}

/// Reads the household's library with this person's own access to it.
public struct LibraryClient: Sendable {
    private let transport: any ServerTransport
    private let device: String

    public init(transport: any ServerTransport = HomelabTransport(), device: String) {
        self.transport = transport
        self.device = device
    }

    /// Identifies this person to screens that draw on their library.
    public func headers(token: String?) -> [String: String] {
        var headers = ["X-Homelab-Device": device]
        headers["X-Homelab-Library"] = token
        return headers
    }

    private func screens(token: String? = nil) -> ScreenClient {
        ScreenClient(transport: transport, headers: headers(token: token))
    }

    public func page(token: String) async throws -> LibraryPage {
        try await screens(token: token).load("media/library")
    }

    public func artwork(for arrival: LibraryArrival, token: String) async throws -> Data? {
        guard let path = arrival.artwork else { return nil }
        return try await screens(token: token).data(path)
    }

    public func signInPrompt() async throws -> SignInPrompt {
        try await screens().load("media/sign-in")
    }

    public func beginSignIn() async throws -> SignInGrant {
        try await screens().submit("media/sign-in")
    }

    /// The person's token, or nil until they approve the grant.
    public func token(for grant: SignInGrant) async throws -> String? {
        struct Poll: Decodable { let token: String? }
        guard Date().timeIntervalSince1970 < grant.expires else { throw ScreenFailure(message: grant.expired) }
        let poll: Poll = try await screens().load("media/sign-in/\(grant.id)")
        return poll.token
    }
}
