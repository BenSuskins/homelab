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
        let client = DownloadClient(key: key, transport: stub)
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
        let client = DownloadClient(key: key, transport: stub)
        for action in [DownloadClient.Action.pause, .resume, .retry, .remove, .deleteFiles] {
            try await client.perform(action, on: item)
        }
        let calls = await stub.sent
        #expect(calls.allSatisfy { $0.value(forHTTPHeaderField: "X-API-Key") == fixture })
        #expect(calls.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
        let posts = calls.filter { $0.httpMethod == "POST" }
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

    private var fixture: String { "qbt_" + String(repeating: "x", count: 28) }
    private var key: DownloadClient.APIKey { DownloadClient.APIKey(fixture)! }

    @Test func loadsQueueWithoutLoginOrCookies() async throws {
        let stub = Script([.init(statusCode: 200, headers: [:], data: Data("[]".utf8))])
        let pasted = try #require(DownloadClient.APIKey(" \(fixture)\n"))
        let client = DownloadClient(key: pasted, transport: stub)
        let items = try await client.list()
        #expect(items.isEmpty)
        let calls = await stub.sent
        #expect(calls.count == 1)
        let request = try #require(calls.first)
        #expect(request.url?.absoluteString == "https://qbittorrent.suskins.co.uk/api/v2/torrents/info")
        #expect(request.value(forHTTPHeaderField: "X-API-Key") == fixture)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.httpBody == nil)
    }

    @Test func rejectsMalformedKeys() {
        for input in ["", "qbt_short", "qbt_" + String(repeating: "•", count: 28),
                      "qbt_\r\n" + String(repeating: "a", count: 26)] {
            #expect(DownloadClient.APIKey(input) == nil)
        }
    }

    @Test func distinguishesNetworkDenialFromInvalidKey() async throws {
        for code in [302, 401, 403] {
            let stub = Script([.init(statusCode: code, headers: [:], data: Data())])
            let client = DownloadClient(key: key, transport: stub)
            do {
                _ = try await client.list()
                Issue.record("Unexpected success")
            } catch DownloadClient.Failure.route { #expect(code == 302) }
            catch DownloadClient.Failure.unauthorized { #expect(code == 401) }
            catch DownloadClient.Failure.forbidden { #expect(code == 403) }
            #expect(await stub.sent.count == 1)
        }
    }

    @Test func rejectedMutationIsNeverReplayed() async throws {
        let stub = Script([.init(statusCode: 401, headers: [:], data: Data())])
        let client = DownloadClient(key: key, transport: stub)
        do {
            try await client.perform(.deleteFiles, on: torrent(String(repeating: "a", count: 40)))
            Issue.record("Expected rejection")
        } catch DownloadClient.Failure.unauthorized {}
        #expect(await stub.sent.count == 1)
    }

    @Test func clearsLegacyCredentialsAndRestoresOnlyKeys() async throws {
        for legacy in ["authelia_session=old; SID=test", #"{"username":"old","password":"old"}"#] {
            let store = InMemoryTokenStore(token: legacy)
            let old = try await DownloadClient.APIKey.restore(from: store)
            #expect(old == nil)
            #expect(await store.token() == nil)
            try await key.save(to: store)
            let saved = try await DownloadClient.APIKey.restore(from: store)
            #expect(saved != nil)
            #expect(await store.token() == fixture)
        }
    }
}

extension DownloadTests {
    private func ok(_ text: String = "") -> SeerrHTTPResponse {
        .init(statusCode: 200, headers: [:], data: Data(text.utf8))
    }

    @Test func bulkQueueCommands() async throws {
        for version in [4, 5] {
            let info = ok("v\(version).1.0")
            let stub = Script([info, ok(), info, ok()])
            let client = DownloadClient(key: key, transport: stub)
            try await client.performAll(.pause)
            try await client.performAll(.resume)
            let calls = await stub.sent.filter { $0.httpMethod == "POST" }
            let names = calls.map { $0.url!.lastPathComponent }
            #expect(names == (version == 5 ? ["stop", "start"] : ["pause", "resume"]))
            #expect(calls.allSatisfy { $0.httpBody == Data("hashes=all".utf8) })
            #expect(calls.allSatisfy { $0.value(forHTTPHeaderField: "X-API-Key") == fixture })
        }
    }

    private struct LimitStub: SeerrHTTPTransport {
        func send(_ request: URLRequest) async throws -> SeerrHTTPResponse {
            guard request.httpMethod == "GET", request.value(forHTTPHeaderField: "X-API-Key") != nil else {
                throw URLError(.badURL)
            }
            let text: String
            switch request.url?.path {
            case "/api/v2/transfer/speedLimitsMode": text = "1\n"
            case "/api/v2/transfer/downloadLimit": text = "2097152"
            case "/api/v2/transfer/uploadLimit": text = "-1"
            default: throw URLError(.badURL)
            }
            return .init(statusCode: 200, headers: [:], data: Data(text.utf8))
        }
    }

    @Test func readsActiveLimits() async throws {
        let client = DownloadClient(key: key, transport: LimitStub())
        let settings = try await client.limits()
        #expect(settings.turtle)
        #expect(settings.label(.download) == "2048 KiB/s")
        #expect(settings.label(.upload) == "Unlimited")
    }

    @Test func writesExplicitModeAndByteLimits() async throws {
        let stub = Script([ok(), ok("1"), ok(), ok("1"), ok(), ok()])
        let client = DownloadClient(key: key, transport: stub)
        try await client.setTurtleMode(true)
        try await client.setLimit(.download, kib: 1024, turtle: true)
        try await client.setLimit(.upload, kib: 0, turtle: true)
        try await client.setTurtleMode(false)
        let posts = await stub.sent.filter { $0.httpMethod == "POST" }
        #expect(posts.map { $0.url!.lastPathComponent } == [
            "setSpeedLimitsMode", "setDownloadLimit", "setUploadLimit", "setSpeedLimitsMode"
        ])
        #expect(posts.map { String(decoding: $0.httpBody!, as: UTF8.self) } == [
            "mode=1", "limit=1048576", "limit=0", "mode=0"
        ])
        #expect(posts.allSatisfy { $0.value(forHTTPHeaderField: "X-API-Key") == fixture })
    }

    @Test func rejectsOutOfRangeAndChangedProfile() async throws {
        let stub = Script([ok("0")])
        let client = DownloadClient(key: key, transport: stub)
        for value in [-1, 2_097_152, Int.max] {
            do {
                try await client.setLimit(.upload, kib: value, turtle: true)
                Issue.record("Invalid rate accepted")
            } catch DownloadClient.Failure.invalid {}
        }
        #expect(await stub.sent.isEmpty)
        do {
            try await client.setLimit(.download, kib: 100, turtle: true)
            Issue.record("Changed mode accepted")
        } catch DownloadClient.Failure.modeChanged {}
        #expect(await stub.sent.count == 1)
        #expect(await stub.sent.first?.httpMethod == "GET")
    }
}
