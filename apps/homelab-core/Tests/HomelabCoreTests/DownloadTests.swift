import Foundation
import Testing
@testable import HomelabCore

struct DownloadTests {
    @Test func queueCommands() async throws {
        let queue = Data("""
        [{"id":"abc","name":"Example","status":"Stalled","retryTitle":"Resume",
          "stopped":false,"progress":0.5,"size":1024}]
        """.utf8)
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: [:], data: queue),
            .init(statusCode: 204, headers: [:], data: Data()),
        ])
        let downloads = HomelabDownloads(transport: transport)
        let items = try await downloads.list()
        let item = try #require(items.first)
        #expect(item.retryTitle == "Resume")
        try await downloads.perform(.retry, on: item)
        let sent = await transport.requests
        #expect(sent.map { $0.url?.relativeString } == ["/queue", "/commands"])
        let body = try #require(sent.last?.httpBody)
        let fields = try JSONDecoder().decode([String:String].self, from: body)
        #expect(fields == ["action":"retry", "id":"abc"])
    }

    @Test func staleLimitDoesNotRetry() async throws {
        let transport = FakeServerTransport(responses: [.init(statusCode: 409, headers: [:], data: Data())])
        let downloads = HomelabDownloads(transport: transport)
        await #expect(throws: HomelabDownloads.Failure.modeChanged) {
            try await downloads.setLimit(.download, kib: 100, turtle: false)
        }
        let sent = await transport.requests
        #expect(sent.count == 1)
        let body = try #require(sent.first?.httpBody)
        let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(fields["action"] as? String == "setLimit")
        #expect(fields["direction"] as? String == "download")
        #expect(fields["turtle"] as? Bool == false)
    }
}
