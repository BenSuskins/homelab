import Foundation
import Testing
@testable import HomelabCore

@MainActor
struct HomeScreensTests {
    private let page = ServerResponse(statusCode: 200, headers: [:], data: Data("""
    {"wait":10,"updated":60,"overview":{"title":"1 host needs attention","tone":"warning","notes":["GitHub is unavailable."]},
     "attention":{"heading":"Needs attention","rows":[{"title":"Media One","detail":"CPU 81%","tone":"warning",
       "button":"Details","opens":"homelab://host?name=Media%20One"}]},
     "tiles":[{"title":"Hosts","value":"2/2","symbol":"server.rack","tone":"hosts","detail":"1 needs attention",
       "opens":"homelab://health"}]}
    """.utf8))

    private func answer(_ status: Int, _ body: String = "") -> ServerResponse {
        .init(statusCode: status, headers: [:], data: Data(body.utf8))
    }

    @Test func drawsWhatTheServerSends() async throws {
        let cache = ScreenCache(fileURL: URL.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json"))
        let screens = HomeScreens(client: ScreenClient(transport: FakeServerTransport(responses: [page])), cache: cache)
        await screens.refresh()
        let shown = try #require(screens.page)
        #expect(shown.delay == .seconds(10))
        #expect(shown.updatedAt == Date(timeIntervalSince1970: 60))
        #expect(shown.attention?.rows.first?.opens.host == "host")
        #expect(shown.tiles.first?.detail == "1 needs attention")
        #expect(HomeScreens(cache: cache).page?.overview.title == "1 host needs attention")
        cache.clear()
    }

    @Test(arguments: [(502, "", true, false), (503, "", true, false), (401, "", false, true), (404, "", false, false),
                      (502, #"{"message":"GitHub is unavailable."}"#, false, false)])
    func tellsAnOutageFromARefusal(status: Int, body: String, down: Bool, signedOut: Bool) async {
        let transport = FakeServerTransport(responses: [page, answer(status, body), page])
        let screens = HomeScreens(client: ScreenClient(transport: transport))
        await screens.refresh()
        await screens.refresh()
        #expect(screens.isServerDown == down)
        #expect(screens.isSignedOut == signedOut)
        #expect(screens.page != nil)
        await screens.refresh()
        #expect(screens.failure == nil)
        #expect(!screens.isServerDown)
    }
}
