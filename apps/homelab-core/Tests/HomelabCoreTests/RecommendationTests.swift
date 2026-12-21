import Foundation
import Testing
@testable import HomelabCore

struct RecommendationTests {
    @Test func preservesShelfAndTitleOrder() async throws {
        let data = Data("""
        [{"id":"weekly","title":"This week","titles":[
          {"id":12,"title":"Zebra","mediaType":"movie"},{"id":3,"title":"Alpha","mediaType":"movie"}]},
         {"id":"more","title":"Next","titles":[{"id":1,"title":"More","mediaType":"tv"}]}]
        """.utf8)
        let transport = FakeServerTransport(responses: [.init(statusCode: 200, headers: [:], data: data)])
        let client = HomelabMedia(transport: transport, tokens: InMemoryTokenStore(token: "session"))
        let shelves = try await client.personalPicks(token: "library")
        #expect(shelves.map(\.title) == ["This week", "Next"])
        #expect(shelves.first?.titles.map(\.id) == [12, 3])
        let sent = await transport.requests
        #expect(sent.map { $0.url?.path } == ["/picks"])
        #expect(sent.first?.value(forHTTPHeaderField: "X-Homelab-Library") == "library")
    }
}
