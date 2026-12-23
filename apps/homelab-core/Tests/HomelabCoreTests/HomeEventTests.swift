import Foundation
import Testing
@testable import HomelabCore

@MainActor
@Suite("Home events")
struct HomeEventTests {
    private func event(_ id: String, at seconds: TimeInterval, _ status: String = "Passed") -> HomeEvent {
        HomeEvent(id: id, time: Date(timeIntervalSince1970: seconds), symbol: "shippingbox", title: id, detail: nil,
                  status: AddonComponent(symbol: "checkmark", label: status, detail: nil, tone: "positive"))
    }

    private func page(_ events: [HomeEvent], next: String? = nil) -> Result<HomeEventPage, URLError> {
        .success(HomeEventPage(events: events, next: next))
    }

    @Test("reads pages from the server's own route")
    func readsPages() async throws {
        let body = Data("""
        {"events":[{"id":"2","time":"2026-01-03T12:00:00Z","symbol":"shippingbox","title":"Update Homelab",
          "status":{"symbol":"circle.dotted","label":"Running","tone":"progress"}}],"next":"17-2"}
        """.utf8)
        let response = ServerResponse(statusCode: 200, headers: [:], data: body)
        let transport = FakeServerTransport(responses: [response, response])
        let provider = HomelabEvents(transport: transport)

        let first = try await provider.events(before: nil)
        #expect(first.events.map(\.title) == ["Update Homelab"])
        #expect(first.events.first?.status.label == "Running")
        #expect(first.events.first?.detail == nil)
        _ = try await provider.events(before: first.next)
        #expect(await transport.requests.map { $0.url?.absoluteString } == ["/events", "/events?before=17-2"])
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
        let url = try #require(URL(string: "/events?before=17-2"))
        let request = try backend.routed(URLRequest(url: url), service: .homelab)
        #expect(request.url?.absoluteString == "https://lab.example.org/v1/events?before=17-2")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer app-session")
    }

    @Test("older pages follow until the last one")
    func loadsOlder() async {
        let provider = FakeEvents([
            page([event("4", at: 40), event("3", at: 30)], next: "3"),
            page([event("2", at: 20), event("1", at: 10)]),
        ])
        let feed = HomeEventFeed(provider: provider)
        await feed.refresh()
        #expect(feed.hasOlder)
        await feed.loadOlder()
        #expect(feed.events.map(\.id) == ["4", "3", "2", "1"])
        #expect(!feed.hasOlder)
        await feed.loadOlder()
        #expect(await provider.cursors == [nil, "3"])
    }

    @Test("a refresh keeps the pages already scrolled through")
    func refreshKeepsOlder() async {
        let provider = FakeEvents([
            page([event("4", at: 40), event("3", at: 30)], next: "3"),
            page([event("2", at: 20, "Running"), event("1", at: 10)], next: "1"),
            page([event("2", at: 50), event("4", at: 40)], next: "4"),
            page([event("0", at: 0)]),
        ])
        let feed = HomeEventFeed(provider: provider)
        await feed.refresh()
        await feed.loadOlder()
        await feed.refresh()
        #expect(feed.events.map(\.id) == ["2", "4", "3", "1"])
        #expect(feed.events.first?.status.label == "Passed")
        await feed.loadOlder()
        #expect(feed.events.map(\.id) == ["2", "4", "3", "1", "0"])
        #expect(await provider.cursors == [nil, "3", nil, "1"])
    }

    @Test("a refresh starts again when it no longer meets the loaded rows")
    func refreshAfterGap() async {
        let provider = FakeEvents([
            page([event("2", at: 20), event("1", at: 10)], next: "1"),
            page([event("9", at: 90), event("8", at: 80)], next: "8"),
        ])
        let feed = HomeEventFeed(provider: provider)
        await feed.refresh()
        await feed.refresh()
        #expect(feed.events.map(\.id) == ["9", "8"])
        #expect(feed.hasOlder)
    }

    @Test("failures keep the rows and can be retried")
    func failures() async {
        let provider = FakeEvents([
            page([event("2", at: 20)], next: "2"),
            .failure(URLError(.timedOut)),
            .failure(URLError(.timedOut)),
            page([event("1", at: 10)]),
        ])
        let feed = HomeEventFeed(provider: provider)
        #expect(feed.lastRefreshedAt == nil)
        await feed.refresh()
        await feed.refresh()
        #expect(feed.refreshFailed)
        await feed.loadOlder()
        #expect(feed.olderFailed)
        #expect(feed.events.map(\.id) == ["2"])
        await feed.loadOlder()
        #expect(!feed.olderFailed)
        #expect(feed.events.map(\.id) == ["2", "1"])
    }

    @Test("a page that arrives after the list started again is dropped")
    func staleOlderPage() async {
        let gate = RequestGate()
        let provider = FakeEvents([
            page([event("2", at: 20)], next: "2"),
            page([event("1", at: 10)]),
            page([event("9", at: 90)], next: "9"),
        ], olderGate: gate)
        let feed = HomeEventFeed(provider: provider)
        await feed.refresh()
        let older = Task { await feed.loadOlder() }
        await gate.waitUntilEntered()
        await feed.refresh()
        await gate.open()
        await older.value
        #expect(feed.events.map(\.id) == ["9"])
        #expect(feed.hasOlder)
    }
}

private actor FakeEvents: HomeEventProviding {
    private var results: [Result<HomeEventPage, URLError>]
    private let olderGate: RequestGate?
    private(set) var cursors: [String?] = []

    init(_ results: [Result<HomeEventPage, URLError>], olderGate: RequestGate? = nil) {
        self.results = results
        self.olderGate = olderGate
    }

    func events(before cursor: String?) async throws -> HomeEventPage {
        cursors.append(cursor)
        guard !results.isEmpty else { throw URLError(.cannotConnectToHost) }
        let result = results.removeFirst()
        if cursor != nil { await olderGate?.wait() }
        return try result.get()
    }
}
