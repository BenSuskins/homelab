import Foundation
import Testing
@testable import HomelabCore

@MainActor
struct LogScreensTests {
    private static func row(_ id: String) -> String {
        """
        {"id":"\(id)","source":"Media · plex","message":"\(id)","code":true,"written":30.5,
         "level":{"label":"ERR","tone":"negative"},
         "detail":{"note":"declared","shape":"Plain","raw":"\(id)","title":"plex",
           "isolate":{"label":"Only plex","name":"container","value":"plex"},
           "readings":[{"label":"Host","value":"Media"},{"label":"Written","time":30.5}],
           "tables":[{"heading":"Stream labels","rows":[{"key":"host","value":"Media"}]}]}}
        """
    }

    private static func list(_ rows: [String], count: Int) -> String {
        """
        {"summary":"\(count) lines","count":\(count),"rows":[\(rows.map(row).joined(separator: ","))],
         "levels":[{"value":"","label":"All","tone":"secondary","count":\(count),"selected":true,"disabled":false},
                   {"value":"error","label":"ERR","tone":"negative","count":\(count),"selected":false,"disabled":false}]}
        """
    }

    private func page(_ rows: [String]) -> ServerResponse {
        .init(statusCode: 200, headers: [:], data: Data("""
        {"detail":"1 container","search":"Search","heading":"Recent entries","list":\(Self.list(rows, count: rows.count)),
         "filters":[{"name":"host","label":"Host","selected":"","menu":true,
           "options":[{"value":"","label":"All hosts"},{"value":"Media","label":"Media"}]}],
         "range":{"name":"window","label":"Range","selected":"day","options":[{"value":"day","label":"24h"}]}}
        """.utf8))
    }

    @Test func sendsEveryChoiceToTheServer() async throws {
        let transport = FakeServerTransport(responses: (0..<5).map { _ in page(["a"]) })
        let screens = LogScreens(client: ScreenClient(transport: transport))
        await screens.refresh()
        let shown = try #require(screens.page)
        #expect(shown.list.rows.first?.writtenAt == Date(timeIntervalSince1970: 30.5))
        #expect(shown.list.rows.first?.detail.readings.last?.date == Date(timeIntervalSince1970: 30.5))
        let host = try #require(shown.filters.first)
        #expect(screens.selection(of: host)?.label == "All hosts")

        await screens.choose("Media", for: host.name)
        #expect(screens.selection(of: host)?.label == "Media")
        let errors = try #require(shown.list.levels.last)
        await screens.toggle(errors)
        #expect(screens.isSelected(errors))
        await screens.find("a+b")
        await screens.find("a+b")
        await screens.clearFilters()
        #expect(screens.search.isEmpty)

        let sent = await transport.requests
        #expect(sent.map { $0.url?.relativeString } == [
            "/logs", "/logs?host=Media", "/logs?host=Media&level=error", "/logs?host=Media&level=error&search=a%2Bb",
            "/logs",
        ])
    }

    @Test func addsLiveLinesOnTop() async throws {
        let transport = LiveTransport(page: page(["a"]), frames: [
            Self.list(["b", "a"], count: 2), Self.list(["c"], count: 2),
        ])
        let screens = LogScreens(client: ScreenClient(transport: transport))
        await screens.open(host: nil)
        for _ in 0..<500 where screens.isLive { try await Task.sleep(for: .milliseconds(10)) }
        #expect(screens.isLive == false)
        #expect(screens.page?.list.rows.map(\.id) == ["c", "b"])
        #expect(screens.failure == nil)
    }

    @Test func keepsTheLastPageWhenTheServerIsAway() async {
        let screens = LogScreens(client: ScreenClient(transport: FakeServerTransport(responses: [page(["a"])])))
        await screens.refresh()
        await screens.open(host: "Media")
        #expect(screens.page != nil)
        #expect(screens.failure != nil)
        #expect(screens.isLive == false)
    }
}

/// Answers with one page, sends the updates and hangs up.
private struct LiveTransport: ServerTransport {
    let page: ServerResponse
    let frames: [String]

    func send(_ request: URLRequest) async throws -> ServerResponse { page }

    func updates(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            for frame in frames { continuation.yield(Data(frame.utf8)) }
            continuation.finish()
        }
    }
}
