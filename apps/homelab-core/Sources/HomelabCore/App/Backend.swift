import Foundation

public struct BackendManifest: Codable, Equatable, Sendable {
    public struct Addon: Codable, Equatable, Sendable {
        public let id: String
        public let settings: Settings?
    }
    public struct Settings: Codable, Equatable, Sendable {
        public let repository: String?
        public let branch: String?
        public let workflows: [String]?
    }
    public let addons: [Addon]
    public struct Placement: Codable, Equatable, Sendable {
        public struct Options: Codable, Equatable, Sendable {
            public let limit: Int?
            public let show_duration: Bool?
            public let hide_when_empty: Bool?
            public let refresh_interval: Int?
        }
        public let view: String
        public let options: Options?
    }
    public struct Layout: Codable, Equatable, Sendable {
        public struct Tab: Codable, Equatable, Sendable, Identifiable {
            public let id, title, symbol: String

            public init(id: String, title: String, symbol: String) {
                self.id = id
                self.title = title
                self.symbol = symbol
            }
        }
        public let navigation: [Tab]?
        public let tabs: [String: [Placement]]
        public let widgets: [Placement]
    }
    public let layout: Layout
    public let name: String
    public let login: String
    public let isAdmin: Bool
    public var github: Addon? { addons.first { $0.id == "github" } }
    public var repository: RepositoryReference? {
        guard let parts = github?.settings?.repository?.split(separator: "/"), parts.count == 2 else { return nil }
        return RepositoryReference(owner: String(parts[0]), name: String(parts[1]), defaultBranch: github?.settings?.branch ?? "main")
    }
    public var workflows: [DispatchableWorkflow] {
        github?.settings?.workflows?.compactMap { DispatchableWorkflow(rawValue: $0) } ?? []
    }
    public func shows(_ tab: String) -> Bool { layout.tabs[tab] != nil }
    public func placement(_ view: String) -> Placement? {
        layout.tabs.values.lazy.flatMap { $0 }.first { $0.view == view }
    }
}

#if os(iOS)
public struct Backend: Codable, Equatable, Sendable, TokenProviding {
    public let origin: URL
    public let manifest: BackendManifest
    private let credential: String

    public func token() async -> String? { credential }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    public static let network: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()
    #if targetEnvironment(simulator)
    private static let store = InMemoryTokenStore()
    #else
    private static let store = KeychainTokenStore(service: HomelabConfiguration.iOS.keychainService,
        account: "backend-v1", accessGroup: HomelabConfiguration.iOS.keychainAccessGroup)
    #endif

    private static let widgetStore = KeychainTokenStore(account: "backend-widget-v1",
        accessGroup: HomelabConfiguration.iOS.appGroup)

    public static func current() async -> Backend? {
        if Bundle.main.bundleURL.pathExtension == "appex" {
            guard let value = await widgetStore.token() else { return nil }
            return try? JSONDecoder().decode(Self.self, from: Data(value.utf8))
        }
        guard let value = await store.token() else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(value.utf8))
    }

    public static func connect(origin: URL, code: String, verifier: String) async throws -> Backend {
        struct Credentials: Decodable { let token, widgetToken: String }
        var exchange = URLRequest(url: origin.appendingPathComponent("v1/session"))
        exchange.httpMethod = "POST"
        exchange.httpBody = try JSONEncoder().encode(["code": code, "verifier": verifier])
        exchange.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await network.data(for: exchange)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.userAuthenticationRequired) }
        let credentials = try JSONDecoder().decode(Credentials.self, from: data)
        let token = credentials.token
        var request = URLRequest(url: origin.appendingPathComponent("v1/manifest"))
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (payload, result) = try await network.data(for: request)
        guard (result as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.userAuthenticationRequired) }
        let manifest = try JSONDecoder().decode(BackendManifest.self, from: payload)
        let backend = Backend(origin: origin, manifest: manifest, credential: token)
        // Never forward credentials from a previous direct-service installation to a new host.
        #if !targetEnvironment(simulator)
        for account in ["plex-library", "seerr-session", "qbittorrent-session", "github-recovery"] {
            try await KeychainTokenStore(account: account).clear()
        }
        #endif
        let group = HomelabConfiguration.iOS.appGroup ?? ""
        SnapshotCache(appGroup: group).clear()
        let health = HealthCache(appGroup: group)
        health.clear()
        health.servicesOnly.clear()
        try await store.save(String(decoding: JSONEncoder().encode(backend), as: UTF8.self))
        let widget = Backend(origin: origin, manifest: manifest, credential: credentials.widgetToken)
        try? await widgetStore.save(String(decoding: JSONEncoder().encode(widget), as: UTF8.self))
        UserDefaults(suiteName: HomelabConfiguration.iOS.appGroup)?.set(
            manifest.layout.widgets.map(\.view), forKey: "enabledWidgets")
        return backend
    }

    func refreshed() async throws -> Backend {
        var request = URLRequest(url: origin.appendingPathComponent("v1/manifest"))
        request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        let (data, response) = try await Self.network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if [401, 403].contains(http.statusCode) { throw URLError(.userAuthenticationRequired) }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let updated = try JSONDecoder().decode(BackendManifest.self, from: data)
        return Backend(origin: origin, manifest: updated, credential: credential)
    }

    func saveManifest() async throws {
        try await Self.store.save(String(decoding: JSONEncoder().encode(self), as: UTF8.self))
        if let value = await Self.widgetStore.token(),
           let previous = try? JSONDecoder().decode(Self.self, from: Data(value.utf8)),
           previous.origin == origin {
            let widget = Backend(origin: origin, manifest: manifest, credential: previous.credential)
            try? await Self.widgetStore.save(String(decoding: JSONEncoder().encode(widget), as: UTF8.self))
        }
        UserDefaults(suiteName: HomelabConfiguration.iOS.appGroup)?.set(
            manifest.layout.widgets.map(\.view), forKey: "enabledWidgets")
    }

    public func disconnect() async {
        try? await Self.store.clear()
        try? await Self.widgetStore.clear()
        UserDefaults(suiteName: HomelabConfiguration.iOS.appGroup)?.removeObject(forKey: "enabledWidgets")
        var request = URLRequest(url: origin.appendingPathComponent("v1/session"), timeoutInterval: 3)
        request.httpMethod = "DELETE"
        request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        _ = try? await Self.network.data(for: request)
    }

    public static func imageData(_ source: URL) async throws -> Data {
        guard let backend = await current(), ["image.tmdb.org", "avatars.githubusercontent.com"].contains(source.host ?? "") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: backend.origin.appendingPathComponent("v1/images" + source.path))
        request.setValue("Bearer " + backend.credential, forHTTPHeaderField: "Authorization")
        let (data, response) = try await network.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    public struct ListItem: Decodable, Sendable {
        public let title, detail: String
    }

    public func list(_ view: String) async throws -> [ListItem] {
        var request = URLRequest(url: origin.appendingPathComponent("v1/views/" + view))
        request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        let (data, response) = try await Self.network.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode([ListItem].self, from: data)
    }

    public var github: URLSessionTransport {
        URLSessionTransport(tokens: self, session: Self.network, apiRoot: origin.appendingPathComponent("v1/addons/github"), usesBackend: true)
    }

    static func routed(_ input: URLRequest, addon: String) async throws -> URLRequest {
        guard let backend = await current(), let source = input.url,
              var components = URLComponents(url: backend.origin, resolvingAgainstBaseURL: false)
        else { throw URLError(.resourceUnavailable) }
        let enabled = backend.manifest.addons.map(\.id)
        let usesSeerrPIN = addon == "plex" && !enabled.contains("plex") && source.path.hasPrefix("/api/v2/pins")
        let route = usesSeerrPIN ? "seerr" : addon
        guard enabled.contains(route) else { throw URLError(.resourceUnavailable) }
        if ["ws", "wss"].contains(source.scheme ?? "") { components.scheme = "wss" }
        components.path = "/v1/addons/" + route + source.path
        components.percentEncodedQuery = URLComponents(url: source, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = input.httpMethod
        request.httpBody = input.httpBody
        for (key, value) in input.allHTTPHeaderFields ?? [:] where key.lowercased().hasPrefix("x-plex-") {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if addon == "seerr" {
            request.setValue(input.value(forHTTPHeaderField: "Cookie"), forHTTPHeaderField: "X-Homelab-Seerr")
        }
        request.setValue("Bearer " + backend.credential, forHTTPHeaderField: "Authorization")
        return request
    }
}
#endif
