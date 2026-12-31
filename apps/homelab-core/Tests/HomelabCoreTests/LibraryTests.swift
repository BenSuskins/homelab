import Foundation
import Testing
@testable import HomelabCore

struct LibraryTests {
    private func client(_ transport: FakeServerTransport) -> LibraryClient {
        LibraryClient(transport: transport, device: "test-device")
    }

    private func reply(_ body: String, status: Int = 200) -> ServerResponse {
        .init(statusCode: status, headers: [:], data: Data(body.utf8))
    }

    @Test func drawsArrivalsAndFetchesTheirArtwork() async throws {
        let transport = FakeServerTransport(responses: [
            reply("""
            {"empty":"No recent additions.","arrivals":[{"id":"home:1","match":"media/match/tv?name=Example","title":"Example",
              "subtitle":"S01E02","artwork":"media/library/artwork/1-12",
              "detail":{"heading":"In your library","lines":["Example · S01E02"],
                "link":{"label":"Open","symbol":"arrow.up.right","url":"https://library.example.org/#!/1"}}}]}
            """),
            reply("poster"),
        ])
        let page = try await client(transport).page(token: "person")
        let arrival = try #require(page.arrivals.first)
        #expect(arrival.match == "media/match/tv?name=Example")
        #expect(arrival.detail.lines == ["Example · S01E02"])
        #expect(try await client(transport).artwork(for: arrival, token: "person") == Data("poster".utf8))
        let sent = await transport.requests
        #expect(sent.map { $0.url?.path } == ["/media/library", "/media/library/artwork/1-12"])
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "X-Homelab-Library") == "person" })
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "X-Homelab-Device") == "test-device" })
    }

    private func grant(expires: Int) -> ServerResponse {
        reply("""
        {"id":456,"expires":\(expires),"waiting":"Waiting","expired":"The code expired.",
         "link":{"label":"Open","symbol":"arrow.up.right","url":"https://accounts.example.org/auth#?code=pin"}}
        """)
    }

    @Test func signsInOnceThePersonApproves() async throws {
        let transport = FakeServerTransport(responses: [
            grant(expires: 4_102_444_800), reply("{}"), reply(#"{"token":"temporary"}"#),
        ])
        let grant = try await client(transport).beginSignIn()
        #expect(try await client(transport).token(for: grant) == nil)
        #expect(try await client(transport).token(for: grant) == "temporary")
        #expect(grant.link.url.absoluteString == "https://accounts.example.org/auth#?code=pin")
        let sent = await transport.requests
        #expect(sent.first?.httpMethod == "POST")
        #expect(sent.map { $0.url?.path } == ["/media/sign-in", "/media/sign-in/456", "/media/sign-in/456"])
    }

    @Test func stopsAskingOnceTheCodeExpires() async throws {
        let transport = FakeServerTransport(responses: [grant(expires: 1)])
        let grant = try await client(transport).beginSignIn()
        let error = await #expect(throws: ScreenFailure.self) { try await client(transport).token(for: grant) }
        #expect(error?.message == "The code expired.")
        #expect(await transport.requests.count == 1)
    }
}
