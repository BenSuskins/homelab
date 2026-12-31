import Foundation
import Testing
@testable import HomelabCore

@MainActor
struct HealthScreensTests {
    private func page(_ range: String) -> ServerResponse {
        .init(statusCode: 200, headers: [:], data: Data("""
        {"range":{"name":"window","label":"Range","selected":"\(range)",
          "options":[{"value":"hour","label":"1h","spoken":"Last hour"},{"value":"week","label":"7d"}]},
         "updated":60,"notice":"Gatus has no endpoint readings.",
         "tiles":[{"title":"Services up","value":"1/2","symbol":"square","tone":"services","alert":"negative"}],
         "hosts":{"heading":"Hosts","rows":[{"name":"Media","detail":"CPU 50%",
           "status":{"label":"Healthy","tone":"positive"},"trend":[{"date":30,"value":0.5}]}]}}
        """.utf8))
    }

    @Test func drawsWhatTheServerSends() async throws {
        let transport = FakeServerTransport(responses: [page("hour")])
        let screens = HealthScreens(client: ScreenClient(transport: transport))
        await screens.refresh()
        let shown = try #require(screens.page)
        #expect(shown.updatedAt == Date(timeIntervalSince1970: 60))
        #expect(shown.tiles.first?.alert == "negative")
        #expect(shown.hosts?.rows.first?.line == [MetricPoint(date: Date(timeIntervalSince1970: 30), value: 0.5)])
        #expect(screens.selectedRange == "hour")
    }

    @Test func keepsTheRangeAndTheLastPage() async throws {
        let transport = FakeServerTransport(responses: [
            page("hour"), page("week"),
            .init(statusCode: 200, headers: [:], data: Data(#"{"updated":60}"#.utf8)),
        ])
        let file = URL.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        let cache = ScreenCache(fileURL: file)
        let screens = HealthScreens(client: ScreenClient(transport: transport), cache: cache)
        await screens.refresh()
        let week = try #require(screens.page?.range.options.last)
        await screens.select(week)
        _ = try await screens.host("Media box")
        // Nothing is left to answer this one.
        await screens.refresh()
        #expect(screens.failure != nil)
        #expect(screens.page?.range.selected == "week")
        let sent = await transport.requests
        #expect(sent.map { $0.url?.relativeString } == [
            "/health", "/health?window=week", "/health/hosts/Media%20box?window=week", "/health?window=week",
        ])
        #expect(HealthScreens(cache: cache).page?.range.selected == "week")
        cache.clear()
        #expect(HealthScreens(cache: cache).page == nil)
    }
}
