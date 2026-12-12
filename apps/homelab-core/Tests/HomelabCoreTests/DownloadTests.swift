import Foundation
import Testing
@testable import HomelabCore

struct DownloadTests {
    actor Stub: SeerrHTTPTransport {
        var sent: [URLRequest] = []
        func send(_ request: URLRequest) async throws -> SeerrHTTPResponse {
            sent.append(request)
            if request.url?.lastPathComponent == "login" {
                return .init(statusCode: 200, headers: ["Set-Cookie": "SID=test; Path=/; HttpOnly"], data: Data("Ok.".utf8))
            }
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
        let client = DownloadClient(credentials: .init(username: "user", password: "test"), transport: stub)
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
        let client = DownloadClient(credentials: .init(username: "user", password: "test"), transport: stub)
        for action in [DownloadClient.Action.pause, .resume, .retry, .remove, .deleteFiles] {
            try await client.perform(action, on: item)
        }
        let posts = await stub.sent.filter { $0.httpMethod == "POST" && $0.url?.lastPathComponent != "login" }
        #expect(posts.map { $0.url!.lastPathComponent } == ["stop", "start", "reannounce", "delete", "delete"])
        #expect(posts[3].httpBody == Data("hashes=\(hash)&deleteFiles=false".utf8))
        #expect(posts[4].httpBody == Data("hashes=\(hash)&deleteFiles=true".utf8))
    }
}

extension DownloadTests {
    private actor Script: SeerrHTTPTransport {
        var sent: [URLRequest] = []
        var responses: [SeerrHTTPResponse]
        init(_ responses: [SeerrHTTPResponse]) { self.responses = responses }
        func send(_ request: URLRequest) async throws -> SeerrHTTPResponse {
            sent.append(request)
            guard !responses.isEmpty else { throw URLError(.badServerResponse) }
            return responses.removeFirst()
        }
    }

    private var credentials: DownloadClient.Credentials {
        .init(username: "user+name", password: "a&b =%£")
    }

    private func login(_ value: String) -> SeerrHTTPResponse {
        .init(statusCode: 200, headers: ["Set-Cookie": "QBT_SID_9091=\(value); Path=/; HttpOnly; Secure"], data: Data("Ok.".utf8))
    }

    @Test func renewsOnceAndEncodesCredentials() async throws {
        let stub = Script([login("one"), .init(statusCode: 403, headers: [:], data: Data()),
                           login("two"), .init(statusCode: 200, headers: [:], data: Data("[]".utf8))])
        let client = DownloadClient(credentials: credentials, transport: stub)
        let items = try await client.list()
        #expect(items.isEmpty)
        let calls = await stub.sent
        #expect(calls.map { $0.url!.lastPathComponent } == ["login", "info", "login", "info"])
        #expect(calls[0].url?.absoluteString == "https://qbittorrent.suskins.co.uk/api/v2/auth/login")
        #expect(calls[0].httpBody == Data("username=user%2Bname&password=a%26b%20%3D%25%C2%A3".utf8))
        #expect(calls[1].value(forHTTPHeaderField: "Cookie") == "QBT_SID_9091=one")
        #expect(calls[2].value(forHTTPHeaderField: "Cookie") == nil)
        #expect(calls[3].value(forHTTPHeaderField: "Cookie") == "QBT_SID_9091=two")
    }

    @Test func loginRejectsRedirectsAndMissingSession() async throws {
        for response in [
            SeerrHTTPResponse(statusCode: 302, headers: ["Location": "https://example.org"], data: Data()),
            SeerrHTTPResponse(statusCode: 200, headers: ["Set-Cookie": "authelia_session=test; Path=/"], data: Data("Fails.".utf8))
        ] {
            let stub = Script([response])
            let client = DownloadClient(credentials: credentials, transport: stub)
            do {
                _ = try await client.list()
                Issue.record("Unexpected login")
            } catch DownloadClient.Failure.route {
                #expect(response.statusCode == 302)
            } catch DownloadClient.Failure.signIn {
                #expect(response.statusCode == 200)
            }
            #expect(await stub.sent.count == 1)
        }
    }

    @Test func expiredMutationIsNeverReplayed() async throws {
        let stub = Script([login("one"), .init(statusCode: 401, headers: [:], data: Data())])
        let client = DownloadClient(credentials: credentials, transport: stub)
        do {
            try await client.perform(.deleteFiles, on: torrent(String(repeating: "a", count: 40)))
            Issue.record("Expected expiry")
        } catch DownloadClient.Failure.expired {}
        #expect(await stub.sent.count == 2)
    }

    @Test func replacesOldBrowserCookies() async throws {
        let store = InMemoryTokenStore(token: "authelia_session=old; SID=test")
        let old = try await DownloadClient.Credentials.restore(from: store)
        #expect(old == nil)
        #expect(await store.token() == nil)
        try await credentials.save(to: store)
        let saved = try await DownloadClient.Credentials.restore(from: store)
        #expect(saved != nil)
    }
}
