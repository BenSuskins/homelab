import Foundation
import Testing
@testable import HomelabCore

struct DownloadTests {
    @Test func drawsWhatTheServerSends() async throws {
        let transport = FakeServerTransport(responses: [.init(statusCode: 200, headers: [:], data: Data("""
        {"notice":"Speed limits unavailable.",
         "actions":[{"label":"Pause all","symbol":"pause.fill","disabled":true}],
         "empty":{"title":"No downloads","message":"Nothing here.","symbol":"tray"},
         "stuck":{"rows":[{"title":"Odd","name":"Odd.Release","notes":["Title mismatch"]}]},
         "active":{"heading":"Downloading","items":[{"id":"abc","title":"Example","detail":"Stalled · 50%","more":["1 GB"],"tone":"warning","progress":0.5,
           "actions":[{"label":"Remove…","destructive":true,"confirm":{"title":"Remove?","message":"Example",
             "actions":[{"label":"Remove and keep files","path":"media/downloads/items/abc/remove"}]}}]}]}}
        """.utf8))])
        let page: DownloadsPage = try await ScreenClient(transport: transport).load(DownloadsPage.path)
        #expect(page.speeds == nil)
        #expect(page.finished == nil)
        #expect(page.stuck?.rows.first?.id == "Odd.Release")
        #expect(page.stuck?.rows.first?.notes == ["Title mismatch"])
        #expect(page.stuck?.rows.first?.action == nil)
        #expect(page.actions.first?.isDisabled == true)
        let remove = try #require(page.active.items.first?.actions.first)
        #expect(remove.isDestructive)
        #expect(remove.path == nil)
        #expect(remove.confirm?.actions.first?.path == "media/downloads/items/abc/remove")
        let sent = await transport.requests
        #expect(sent.map { $0.url?.relativeString } == ["/media/downloads"])
    }

    @Test func postsOnceAndKeepsTheServersExplanation() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 409, headers: [:], data: Data(#"{"message":"Speed mode changed."}"#.utf8)),
        ])
        let error = await #expect(throws: ScreenFailure.self) {
            try await ScreenClient(transport: transport).post("media/downloads/speeds/normal/download", value: 100)
        }
        #expect(error?.message == "Speed mode changed.")
        let sent = await transport.requests
        #expect(sent.count == 1)
        #expect(sent.first?.httpMethod == "POST")
        let body = try #require(sent.first?.httpBody)
        #expect(try JSONDecoder().decode([String: Int].self, from: body) == ["value": 100])
    }
}
