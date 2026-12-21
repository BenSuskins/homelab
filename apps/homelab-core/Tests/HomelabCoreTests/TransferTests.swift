import Foundation
import Testing
@testable import HomelabCore

struct TransferTests {
    @Test func displaysServerPresentation() async throws {
        let data = Data("""
        {"details":{"id":8,"title":"Show"},"current":{"id":7,"status":2,
         "transfer":{"label":"Almost ready","fraction":0.9},
         "badges":[{"symbol":"star","tone":"positive","label":"Custom label"}]},
         "summary":"Series","requested":[],"remaining":[{"seasonNumber":4}],"editSeasons":[2,4],
         "seasonHeading":"Your seasons","more":true,"requestLabel":"More episodes",
         "quality":"Library quality","defaultLabel":"Default","profiles":[{"id":2,"name":"HD"}],
         "edit":false,"deleteRequest":true}
        """.utf8)
        let transport = FakeServerTransport(responses: [.init(statusCode: 200, headers: [:], data: data)])
        let client = HomelabMedia(transport: transport, tokens: InMemoryTokenStore(token: "session"))
        let result = SeerrSearchResult(id: 8, mediaType: .tv, title: "Show")
        let plan = try await client.presentation(for: result, selected: 7)
        #expect(plan.current?.transfer?.label == "Almost ready")
        #expect(plan.current?.badges?.first?.label == "Custom label")
        #expect(plan.remaining.map(\.seasonNumber) == [4])
        #expect(plan.profiles.first?.name == "HD")
        #expect(!plan.edit && plan.deleteRequest)
        let sent = await transport.requests
        #expect(sent.map { $0.url?.relativeString } == ["/presentation/tv/8?selected=7"])
    }
}
