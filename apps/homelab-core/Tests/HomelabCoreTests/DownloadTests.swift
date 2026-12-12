import Foundation
import Testing
@testable import HomelabCore

struct DownloadTests {
    actor Stub: SeerrHTTPTransport {
        var sent: [URLRequest] = []
        func send(_ request: URLRequest) async throws -> SeerrHTTPResponse {
            sent.append(request)
            return .init(statusCode: 200, headers: [:], data: Data("v5.1.0".utf8))
        }
    }

    func torrent(_ hash: String) throws -> Torrent {
        try JSONDecoder().decode(Torrent.self, from: Data("""
        {"hash":"\(hash)","name":"Test","state":"stalledDL","progress":0.25,
         "dlspeed":0,"size":800,"eta":8640000,"priority":1}
        """.utf8))
    }

    @Test func singleTargetOnly() async throws {
        let stub = Stub()
        let client = DownloadClient(session: "SID=test", transport: stub)
        for value in ["all", "", String(repeating: "a", count: 39) + "|"] {
            do {
                try await client.perform(.deleteFiles, on: torrent(value))
                Issue.record("Unexpected target accepted")
            } catch DownloadClient.Failure.invalid {}
        }
        #expect(await stub.sent.isEmpty)
    }

    @Test func actions() async throws {
        let stub = Stub()
        let hash = String(repeating: "a", count: 40)
        let item = try torrent(hash)
        #expect(item.problem && !item.detail.contains("ETA"))
        let client = DownloadClient(session: "SID=test", transport: stub)
        for action in [DownloadClient.Action.pause, .resume, .retry, .remove, .deleteFiles] {
            try await client.perform(action, on: item)
        }
        let posts = await stub.sent.filter { $0.httpMethod == "POST" }
        #expect(posts.map { $0.url!.lastPathComponent } == ["stop", "start", "reannounce", "delete", "delete"])
        #expect(posts[3].httpBody == Data("hashes=\(hash)&deleteFiles=false".utf8))
        #expect(posts[4].httpBody == Data("hashes=\(hash)&deleteFiles=true".utf8))
    }
}
