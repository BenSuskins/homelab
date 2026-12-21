import Foundation

public struct PlexPINGrant: Sendable, Equatable {
    public let id: Int
    public let authorizationURL: URL
    public let expiresAt: Date

    public init(id: Int, authorizationURL: URL, expiresAt: Date) {
        self.id = id
        self.authorizationURL = authorizationURL
        self.expiresAt = expiresAt
    }
}

public enum PlexPINFailure: Error, Equatable, Sendable {
    case network(String)
    case rejected(Int)
    case malformedResponse(String)
    case expired

    public var displayMessage: String {
        switch self {
        case .network: "Cannot reach Plex"
        case .rejected(let status): "Plex returned HTTP \(status)"
        case .malformedResponse: "Plex returned an unexpected response"
        case .expired: "The Plex sign-in code expired. Start again."
        }
    }
}

/// Plex PIN sign-in. The Plex token only exists long enough to exchange it
/// with Seerr; this client never writes it to persistent storage.
public struct PlexPINClient: Sendable {
    public static let product = "Homelab iOS"

    private let transport: any SeerrHTTPTransport
    private let baseURL: URL
    public let clientIdentifier: String

    public init(
        transport: any SeerrHTTPTransport = URLSessionSeerrTransport(feature: .plex),
        baseURL: URL = URL(string: "https://plex.tv")!,
        clientIdentifier: String = UUID().uuidString
    ) {
        self.transport = transport
        self.baseURL = baseURL
        self.clientIdentifier = clientIdentifier
    }

    public func createGrant(now: Date = Date()) async throws(PlexPINFailure) -> PlexPINGrant {
        guard let url = URL(string: "api/v2/pins?strong=true", relativeTo: baseURL)?.absoluteURL else {
            throw .malformedResponse("Could not build PIN URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        addHeaders(to: &request)
        let response = try await send(request)
        guard (200..<300).contains(response.statusCode) else { throw .rejected(response.statusCode) }

        let payload: PINPayload
        do { payload = try JSONDecoder().decode(PINPayload.self, from: response.data) }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .plex, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
        guard let id = payload.id, let code = payload.code else {
            throw .malformedResponse("Plex did not return a PIN")
        }
        guard let authorizationURL = authorizationURL(code: code) else {
            throw .malformedResponse("Could not build Plex authorization URL")
        }
        let expiry = payload.expiresIn.map { now.addingTimeInterval(TimeInterval($0)) }
            ?? now.addingTimeInterval(300)
        return PlexPINGrant(id: id, authorizationURL: authorizationURL, expiresAt: expiry)
    }

    /// Returns nil while the user has not approved the PIN.
    public func poll(_ grant: PlexPINGrant) async throws(PlexPINFailure) -> String? {
        guard Date() < grant.expiresAt else { throw .expired }
        guard let url = URL(string: "api/v2/pins/\(grant.id)", relativeTo: baseURL)?.absoluteURL else {
            throw .malformedResponse("Could not build PIN polling URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        addHeaders(to: &request)
        let response = try await send(request)
        guard (200..<300).contains(response.statusCode) else { throw .rejected(response.statusCode) }

        do { return try JSONDecoder().decode(PINPayload.self, from: response.data).authToken }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .plex, operation: .decode, outcome: .decoding))
            throw .malformedResponse(String(describing: error))
        }
    }

    private func send(_ request: URLRequest) async throws(PlexPINFailure) -> SeerrHTTPResponse {
        do { return try await transport.send(request) }
        catch { throw .network((error as NSError).localizedDescription) }
    }

    private func addHeaders(to request: inout URLRequest) {
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.product, forHTTPHeaderField: "X-Plex-Product")
        request.setValue(clientIdentifier, forHTTPHeaderField: "X-Plex-Client-Identifier")
    }

    private func authorizationURL(code: String) -> URL? {
        var components = URLComponents(string: "https://app.plex.tv/auth")
        var fragment = URLComponents()
        fragment.queryItems = [
            URLQueryItem(name: "clientID", value: clientIdentifier),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "context[device][product]", value: Self.product),
        ]
        components?.fragment = "?\(fragment.percentEncodedQuery ?? "")"
        return components?.url
    }

    private struct PINPayload: Decodable {
        let id: Int?
        let code: String?
        let authToken: String?
        let expiresIn: Int?

        enum CodingKeys: String, CodingKey {
            case id, code, authToken
            case expiresIn = "expires_in"
        }
    }
}
