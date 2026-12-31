import Foundation
import Testing
@testable import HomelabCore

struct WidgetPagesTests {
    private let page = ServerResponse(statusCode: 200, headers: [:], data: Data("""
    {"updated":60,"expires":3600,"refresh":900,"now":\(WidgetPagesTests.face("All green")),"expired":\(WidgetPagesTests.face("Last known status"))}
    """.utf8))

    private static func face(_ heading: String) -> String {
        """
        {"tone":"positive","small":{"heading":"Homelab","title":"Update","detail":"passed","time":60,"bars":["positive"]},
         "wide":{"heading":"\(heading)","rows":[{"title":"Update","detail":"passed","time":60,"tone":"positive"}]},
         "lock":{"symbol":"server.rack","short":"OK","heading":"Homelab","title":"Update","inline":"Update · passed"}}
        """
    }

    @Test func keepsTheLastPageForWhenTheServerIsAway() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let transport = FakeServerTransport(responses: [page])
        let pages = WidgetPages(client: ScreenClient(transport: transport)) {
            ScreenCache(fileURL: folder.appendingPathComponent($0.rawValue))
        }
        #expect(pages.saved(.pulls) == nil)
        let first = try #require(await pages.latest(.pulls))
        // Nothing is left to answer this one.
        let second = try #require(await pages.latest(.pulls))
        #expect(first.updatedAt == second.updatedAt)
        let sent = await transport.requests
        #expect(sent.first?.url?.relativeString == "/widgets/pulls")
        #expect(pages.saved(.health) == nil)
        pages.clear()
        #expect(pages.saved(.pulls) == nil)
    }

    @Test func showsTheOldFaceOnceItExpires() async throws {
        let shown = try JSONDecoder().decode(WidgetPage.self, from: page.data)
        let soon = Date(timeIntervalSince1970: 180)
        #expect(shown.face(at: soon).wide.heading == "All green")
        #expect(shown.face(at: soon).small.caption(now: soon) == "passed · 2m ago")
        #expect(shown.face(at: soon).lock.caption(now: soon).isEmpty)
        #expect(shown.face(at: shown.expiresAt).wide.heading == "Last known status")
        #expect(shown.pause == 900)
    }
}
