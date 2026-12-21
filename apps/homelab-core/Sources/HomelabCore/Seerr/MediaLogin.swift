import Foundation

public struct PlexPINGrant: Decodable, Sendable, Equatable {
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

extension HomelabMedia {
    public func createGrant() async throws(PlexPINFailure) -> PlexPINGrant {
        let data = try await loginRequest("/login", method: "POST")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do { return try decoder.decode(PlexPINGrant.self, from: data) }
        catch { throw .malformedResponse("Invalid sign-in grant") }
    }

    public func poll(_ grant: PlexPINGrant) async throws(PlexPINFailure) -> String? {
        guard Date() < grant.expiresAt else { throw .expired }
        struct Poll: Decodable { let token: String }
        let data = try await loginRequest("/login/\(grant.id)", method: "GET")
        guard let result = try? JSONDecoder().decode(Poll.self, from: data) else {
            throw .malformedResponse("Invalid sign-in response")
        }
        return result.token.isEmpty ? nil : result.token
    }

    private func loginRequest(_ path: String, method: String) async throws(PlexPINFailure) -> Data {
        guard let url = URL(string: path) else { throw .malformedResponse("Invalid login path") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(clientIdentifier, forHTTPHeaderField: "X-Homelab-Device")
        let response: ServerResponse
        do { response = try await library.send(request) }
        catch { throw .network(error.localizedDescription) }
        guard response.statusCode == 200 else { throw .rejected(response.statusCode) }
        return response.data
    }
}
