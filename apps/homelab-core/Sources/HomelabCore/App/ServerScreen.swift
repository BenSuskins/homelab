import Foundation

/// A button that the server describes. Tapping it posts to `path`, or shows `confirm` first.
public struct ScreenAction: Decodable, Identifiable, Sendable {
    public struct Confirmation: Decodable, Sendable {
        public let title, message: String
        public let actions: [ScreenAction]
    }

    public let label: String
    public let symbol: String?
    public let path: String?
    public let confirm: Confirmation?
    let destructive, disabled: Bool?

    public var id: String { label }
    public var isDestructive: Bool { destructive ?? false }
    public var isDisabled: Bool { disabled ?? false }
}

public struct ScreenToggle: Decodable, Sendable {
    public let label, symbol, detail, path: String
    public let on: Bool
}

public struct ScreenNumberField: Decodable, Identifiable, Sendable {
    public let label, value, title, heading, detail, prompt, unit, note, invalid, path: String
    public let maximum: Int
    public var id: String { path }
}

public struct ScreenEmpty: Decodable, Sendable {
    public let title, message, symbol: String
}

public struct ScreenLink: Decodable, Sendable {
    public let label, symbol: String
    public let url: URL
}

/// A refusal from the server, in the server's own words where it sent any.
public struct ScreenFailure: Error, Equatable {
    public let message: String

    init(message: String) { self.message = message }

    init(response: ServerResponse) {
        struct Payload: Decodable { let message: String }
        if let payload = try? JSONDecoder().decode(Payload.self, from: response.data) {
            message = payload.message
        } else if response.statusCode == 401 {
            message = "Sign in to Homelab again."
        } else {
            message = "The Homelab server refused the request."
        }
    }
}

/// Loads screens and posts their actions. Paths come from the server, relative to /v1.
public struct ScreenClient: Sendable {
    private let transport: any ServerTransport
    private let headers: [String: String]

    public init(
        transport: any ServerTransport = HomelabTransport(service: .homelab), headers: [String: String] = [:]
    ) {
        self.transport = transport
        self.headers = headers
    }

    public func load<Screen: Decodable>(_ path: String) async throws -> Screen {
        try JSONDecoder().decode(Screen.self, from: await data(path))
    }

    public func data(_ path: String) async throws -> Data {
        try await send(path, method: "GET")
    }

    /// Posts and reads the screen that comes back.
    public func submit<Screen: Decodable>(_ path: String) async throws -> Screen {
        let data = try await send(path, method: "POST")
        return try JSONDecoder().decode(Screen.self, from: data)
    }

    public func post(_ path: String, value: Int? = nil) async throws {
        let body = try value.map { try JSONEncoder().encode(["value": $0]) }
        _ = try await send(path, method: "POST", body: body)
    }

    private func send(_ path: String, method: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: "/" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let response = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else { throw ScreenFailure(response: response) }
        return response.data
    }
}
