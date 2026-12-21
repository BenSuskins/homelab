import Foundation
import Testing
@testable import HomelabCore

@Suite struct DiagnosticsTests {
    @Test func boundedAndClearable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Diagnostics(directory: directory, limit: 2)
        store.record(DiagnosticEvent(feature: .plex, operation: .discovery, outcome: .timeout))
        store.record(DiagnosticEvent(feature: .plex, operation: .connection, outcome: .http, status: 401))
        store.record(DiagnosticEvent(feature: .github, operation: .request, outcome: .network))
        #expect(store.events().count == 2)
        #expect(store.events().first?.status == 401)
        store.clear()
        #expect(store.events().isEmpty)
    }

    @Test func deduplicatesAndRejectsUnsafeValues() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Diagnostics(directory: directory)
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                            userInfo: [NSLocalizedDescriptionKey: "secret-token https://private.example/media-title"])
        store.failure(.plex, .request, error: error)
        store.failure(.plex, .request, error: error)
        #expect(store.events().count == 1)
        #expect(store.events().first?.outcome == .timeout)
        let text = try String(contentsOf: directory.appendingPathComponent("events.json"), encoding: .utf8)
        #expect(!text.contains("secret-token"))
        #expect(!text.contains("private.example"))
        #expect(!text.contains("media-title"))
        #expect(DiagnosticEvent(feature: .plex, operation: .request, outcome: .http, status: 999).status == nil)
    }

    @Test func concurrentWritersPreserveEvents() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Diagnostics(directory: directory, limit: 200)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<100 {
                group.addTask {
                    store.record(DiagnosticEvent(feature: .plex, operation: .request, outcome: .http, status: 400 + index))
                }
            }
        }
        #expect(store.events().count == 100)
    }

    @Test func unavailableStoreDoesNotThrow() {
        let store = Diagnostics(directory: URL(fileURLWithPath: "/dev/null/diagnostics"))
        store.record(DiagnosticEvent(feature: .plex, operation: .request, outcome: .network))
        #expect(store.events().isEmpty)
        store.clear()
    }
}

private struct PlexFallbackTransport: SeerrHTTPTransport {
    func send(_ request: URLRequest) async throws -> SeerrHTTPResponse {
        if request.url?.host == "clients.plex.tv" {
            let data = Data(#"[{"provides":"server","clientIdentifier":"private-id","accessToken":"private-token","connections":[{"uri":"https://first.example","local":true},{"uri":"https://second.example","local":false}]}]"#.utf8)
            return SeerrHTTPResponse(statusCode: 200, headers: [:], data: data)
        }
        if request.url?.host == "first.example" { throw URLError(.timedOut) }
        let data = Data(#"{"MediaContainer":{"Directory":[]}}"#.utf8)
        return SeerrHTTPResponse(statusCode: 200, headers: [:], data: data)
    }
}

extension DiagnosticsTests {
    @Test func plexFallbackRecordsFailureWithoutSensitiveData() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let diagnostics = Diagnostics(directory: directory)
        let client = PlexLibraryClient(clientIdentifier: "private-client", transport: PlexFallbackTransport(), diagnostics: diagnostics)
        let arrivals = try await client.recent(using: "private-account-token")
        #expect(arrivals.isEmpty)
        #expect(diagnostics.events().contains { $0.feature == .plex && $0.operation == .connection && $0.outcome == .timeout })
        let text = try String(contentsOf: directory.appendingPathComponent("events.json"), encoding: .utf8)
        #expect(!text.contains("private"))
        #expect(!text.contains("example"))
    }
}
