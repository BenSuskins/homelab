import Foundation
import Testing
@testable import HomelabCore

@MainActor
@Suite("Home activity")
struct ActivityTests {
    private static let payload = """
    {"entries":[
      {"id":"github:2","time":"2026-01-03T12:00:00Z","title":"Update Homelab","source":"github",
       "status":{"symbol":"circle.dotted","label":"Running","tone":"progress"}},
      {"id":"seerr:5","time":"2026-01-02T12:00:00Z","title":"Arrival","detail":"Movie","source":"seerr",
       "status":{"symbol":"checkmark","label":"Available","tone":"positive"}}],
     "failed":[]}
    """

    private func response(_ body: String = payload, status: Int = 200, media: String? = nil) -> ServerResponse {
        ServerResponse(statusCode: status, headers: media.map { ["X-Homelab-Media": $0] } ?? [:], data: Data(body.utf8))
    }

    private func entry(_ id: String, _ source: String, at seconds: TimeInterval) -> ActivityEntry {
        ActivityEntry(id: id, time: Date(timeIntervalSince1970: seconds), title: id, detail: nil, source: source,
                      status: AddonComponent(symbol: "clock", label: "Queued", detail: nil, tone: "progress"))
    }

    @Test("sends the media session and keeps a renewed one")
    func renewsMediaSession() async throws {
        let transport = FakeServerTransport(responses: [response(media: "renewed")])
        let tokens = InMemoryTokenStore(token: "alex")
        let feed = try await HomelabActivity(transport: transport, mediaTokens: tokens).activity()

        #expect(feed.entries.map(\.title) == ["Update Homelab", "Arrival"])
        #expect(feed.entries.last?.detail == "Movie")
        #expect(feed.entries.first?.status.label == "Running")
        let sent = await transport.requests
        #expect(sent.first?.url?.path == "/activity")
        #expect(sent.first?.value(forHTTPHeaderField: "X-Homelab-Media") == "alex")
        #expect(await tokens.token() == "renewed")
    }

    @Test("loads without a media session")
    func loadsWithoutMediaSession() async throws {
        let transport = FakeServerTransport(responses: [response(media: "stray")])
        let tokens = InMemoryTokenStore()
        _ = try await HomelabActivity(transport: transport, mediaTokens: tokens).activity()

        let sent = await transport.requests
        #expect(sent.first?.value(forHTTPHeaderField: "X-Homelab-Media") == nil)
        #expect(await tokens.token() == nil)
    }

    @Test("an app sign-in failure leaves the media session alone")
    func rejectionKeepsMediaSession() async {
        let transport = FakeServerTransport(responses: [response("", status: 401)])
        let tokens = InMemoryTokenStore(token: "alex")
        await #expect(throws: URLError.self) {
            try await HomelabActivity(transport: transport, mediaTokens: tokens).activity()
        }
        #expect(await tokens.token() == "alex")
    }

    @Test("the feed is read from the signed-in server")
    func routesToServer() throws {
        let data = Data("""
        {"origin":"https://lab.example.org","credential":"app-session","manifest":{
          "name":"Test","login":"alex","isAdmin":false,"addons":[{"id":"github"}],
          "layout":{"tabs":{},"widgets":[]}
        }}
        """.utf8)
        let backend = try JSONDecoder().decode(Backend.self, from: data)
        let url = try #require(URL(string: "/activity"))
        let request = try backend.routed(URLRequest(url: url), service: .homelab)
        #expect(request.url?.absoluteString == "https://lab.example.org/v1/activity")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer app-session")
    }

    @Test("a failed source keeps its earlier entries in order")
    func partialFailure() async {
        let provider = FakeActivity([
            .success(ActivityFeed(entries: [entry("github:1", "github", at: 20), entry("seerr:1", "seerr", at: 10)], failed: [])),
            .success(ActivityFeed(entries: [entry("github:2", "github", at: 5)], failed: ["seerr"])),
            .success(ActivityFeed(entries: [], failed: [])),
        ])
        let monitor = ActivityMonitor(provider: provider)
        #expect(monitor.lastRefreshedAt == nil)
        await monitor.refresh()
        #expect(monitor.failureMessage == nil)
        await monitor.refresh()
        #expect(monitor.entries.map(\.id) == ["seerr:1", "github:2"])
        #expect(monitor.failureMessage == "Could not load media requests.")
        await monitor.refresh()
        #expect(monitor.entries.isEmpty)
        #expect(monitor.failureMessage == nil)
        #expect(monitor.lastRefreshedAt != nil)
    }

    @Test("a complete failure keeps the last feed")
    func completeFailure() async {
        let provider = FakeActivity([
            .success(ActivityFeed(entries: [entry("github:1", "github", at: 20)], failed: [])),
            .failure(URLError(.timedOut)),
        ])
        let monitor = ActivityMonitor(provider: provider)
        await monitor.refresh()
        await monitor.refresh()
        #expect(monitor.entries.map(\.id) == ["github:1"])
        #expect(monitor.failureMessage == "Could not load recent activity.")
    }

    @Test("signing out of media discards requests still on their way")
    func forgetDuringRefresh() async {
        let gate = RequestGate()
        let provider = FakeActivity([
            .success(ActivityFeed(entries: [entry("seerr:1", "seerr", at: 10)], failed: [])),
            .success(ActivityFeed(entries: [entry("github:1", "github", at: 20)], failed: [])),
        ], gate: gate)
        let monitor = ActivityMonitor(provider: provider)
        let refresh = Task { await monitor.refresh() }
        await gate.waitUntilEntered()
        monitor.forget(ActivitySourceID.mediaRequests)
        await gate.open()
        await refresh.value
        #expect(monitor.entries.map(\.id) == ["github:1"])
    }
}

private actor FakeActivity: ActivityProviding {
    private var results: [Result<ActivityFeed, URLError>]
    private let gate: RequestGate?

    init(_ results: [Result<ActivityFeed, URLError>], gate: RequestGate? = nil) {
        self.results = results
        self.gate = gate
    }

    func activity() async throws -> ActivityFeed {
        await gate?.wait()
        guard !results.isEmpty else { throw URLError(.cannotConnectToHost) }
        return try results.removeFirst().get()
    }
}
