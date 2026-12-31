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
    /// Asks for Face ID or the passcode first, with this reason.
    let authorize: String?
    let spoken: String?
    let destructive, disabled: Bool?

    public var id: String { label }
    /// What VoiceOver says.
    public var spokenLabel: String { spoken ?? label }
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

/// Something to tell the person after an action that worked.
public struct ScreenNotice: Decodable, Sendable {
    public let message: String
}

/// How far some work has got on the server. `next` holds a newer answer, until the work has ended.
public struct ScreenProgress: Decodable, Sendable {
    public let message: String
    public let tone, next: String?
    let wait: Int?

    public var delay: Duration { .seconds(max(wait ?? 0, 1)) }
}

public struct ScreenFilter: Decodable, Identifiable, Sendable {
    public struct Option: Decodable, Hashable, Identifiable, Sendable {
        public let value, label: String
        let spoken: String?

        public var id: String { value }

        /// What VoiceOver says, for a label that is too short to say aloud.
        public var spokenLabel: String { spoken ?? label }
    }

    public let name, label, selected: String
    public let options: [Option]
    let menu: Bool?

    public var id: String { name }
    public var isMenu: Bool { menu ?? false }
}

/// A refusal from the server, in the server's own words where it sent any.
public struct ScreenFailure: Error, Equatable {
    public let message: String

    /// The product behind the screen wants the person to sign in again.
    public let needsSignIn: Bool

    /// The status of an answer that the server itself did not explain.
    private var status: Int?

    /// Something in front of the server answered, because the server is down.
    var isOutage: Bool {
        guard let status else { return false }
        return (502...504).contains(status)
    }

    /// This device is no longer signed in to the server.
    var isSignedOut: Bool { status == 401 }

    init(message: String, needsSignIn: Bool = false) {
        self.message = message
        self.needsSignIn = needsSignIn
    }

    init(response: ServerResponse) {
        struct Payload: Decodable {
            let message: String
            let signIn: Bool?
        }
        if let payload = try? JSONDecoder().decode(Payload.self, from: response.data) {
            self.init(message: payload.message, needsSignIn: payload.signIn ?? false)
            return
        }
        let signedOut = response.statusCode == 401
        self.init(message: signedOut ? "Sign in to Homelab again." : "The Homelab server refused the request.")
        status = response.statusCode
    }
}

/// Loads screens and posts their actions. Paths come from the server, relative to /v1.
/// `session` is the person's own sign-in to the product behind the screens. The server may renew it.
public struct ScreenClient: Sendable {
    private static let sessionHeader = "X-Homelab-Media"

    private let transport: any ServerTransport
    private let headers: [String: String]
    private let session: (any TokenStoring)?

    public init(
        transport: any ServerTransport = HomelabTransport(), headers: [String: String] = [:],
        session: (any TokenStoring)? = nil
    ) {
        self.transport = transport
        self.headers = headers
        self.session = session
    }

    public func load<Screen: Decodable>(_ path: String) async throws -> Screen {
        try JSONDecoder().decode(Screen.self, from: await data(path))
    }

    public func data(_ path: String) async throws -> Data {
        try await send(path, method: "GET")
    }

    /// Every screen that the server sends on this path, until one side hangs up.
    public func updates<Screen: Decodable & Sendable>(_ path: String) -> AsyncThrowingStream<Screen, Error> {
        AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    guard let url = URL(string: "/" + path) else { throw URLError(.badURL) }
                    for try await data in transport.updates(URLRequest(url: url)) {
                        continuation.yield(try JSONDecoder().decode(Screen.self, from: data))
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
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

    /// Posts a form. The notice is nil when there is nothing more to say.
    public func post(_ path: String, form: some Encodable & Sendable) async throws -> ScreenNotice? {
        let data = try await send(path, method: "POST", body: JSONEncoder().encode(form))
        return data.isEmpty ? nil : try JSONDecoder().decode(ScreenNotice.self, from: data)
    }

    private func send(_ path: String, method: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: "/" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(await session?.token(), forHTTPHeaderField: Self.sessionHeader)
        let response = try await transport.send(request)
        if let session, let renewed = response.header(Self.sessionHeader), !renewed.isEmpty {
            try await session.save(renewed)
        }
        guard (200..<300).contains(response.statusCode) else {
            let failure = ScreenFailure(response: response)
            if failure.needsSignIn { try? await session?.clear() }
            throw failure
        }
        return response.data
    }
}
