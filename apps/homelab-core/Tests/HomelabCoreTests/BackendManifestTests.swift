import Foundation
import Testing
@testable import HomelabCore

@Suite("Backend manifest")
struct BackendManifestTests {
    @Test func customRepositoryAndOptions() throws {
        let data = Data("""
        {
          "name": "Test lab", "login": "alex", "isAdmin": false,
          "addons": [{"id":"github","settings":{"repository":"example/ops","branch":"prod","workflows":["restart.yaml"]}}],
          "layout": {"navigation":[{"id":"home","title":"Dashboard","symbol":"house"}],
                     "tabs":{"home":[{"view":"github.activity","options":{"limit":3,"show_duration":false}}]},"widgets":[]}
        }
        """.utf8)
        let manifest = try JSONDecoder().decode(BackendManifest.self, from: data)
        #expect(!manifest.isAdmin)
        #expect(manifest.repository?.slug == "example/ops")
        #expect(manifest.repository?.defaultBranch == "prod")
        #expect(manifest.workflows.map(\.fileName) == ["restart.yaml"])
        #expect(manifest.layout.navigation?.first?.title == "Dashboard")
        #expect(manifest.shows("home"))
        #expect(!manifest.shows("health"))
        #expect(manifest.placement("github.activity")?.options?.limit == 3)
        #expect(manifest.placement("github.activity")?.options?.show_duration == false)
        #expect(DispatchableWorkflow(rawValue: "../untrusted.yml") == nil)
    }

    @MainActor @Test func userCannotTriggerOrCancel() async {
        let client = GitHubClient(transport: DemoGitHubTransport())
        let state = AppState(client: client, workflows: [.update], canWrite: false,
                             cache: SnapshotCache(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        state.adopt(.make(runs: [:], pullRequests: [], lastRefreshedAt: Date(), workflows: [.update]))
        #expect(!state.canTrigger(.update))
        #expect(!state.canCancel(.update))
        await state.trigger(.update)
        #expect(state.snapshot.row(for: .update)?.status == .never)
    }

    private struct BackendTransport: GitHubTransport {

        func send(_ request: GitHubRequest) async throws(GitHubFailure) -> Data {
            switch request {
            case .get("runs/update.yml?limit=1"):
                return Data(#"[{"identifier":3,"status":"running","url":"https://example.org","finishedAt":null}]"#.utf8)
            case .get("pulls/7"):
                return Data(#"{"body":"A change","base":{"ref":"main"}}"#.utf8)
            case .get("pulls"):
                return Data(#"[{"number":7,"title":"Update","authorLogin":"alex","isDraft":false,"readiness":"mergeable","createdAt":"2026-01-01T00:00:00Z","url":"https://example.org"}]"#.utf8)
            case .post("dispatch/update.yml"), .post("cancel/3"), .put("merge/7"):
                return Data()
            default:
                throw .malformedResponse("Unexpected backend request")
            }
        }
    }

    @Test func backendSuppliesDeploymentSummariesAndOwnsWritePayloads() async throws {
        let client = HomelabDeploymentService(transport: BackendTransport())
        let run = try await client.latestRun(for: .update)
        let pulls = try await client.openPullRequests()
        let description = try await client.pullRequestDescription(number: 7)
        #expect(description.body == "A change")
        #expect(run?.status == .running)
        #expect(pulls.first?.canMerge == true)
        try await client.dispatch(.update)
        try await client.cancelRun(identifier: 3)
        try await client.squashMerge(pullRequestNumber: 7)
    }
}

extension BackendManifestTests {
    @Test func addonRequestsStayOnTheSignedInServer() throws {
        let data = Data("""
        {"origin":"https://lab.example.org","credential":"app-session","manifest":{
          "name":"Test","login":"alex","isAdmin":false,"addons":[{"id":"seerr"}],
          "layout":{"tabs":{},"widgets":[]}
        }}
        """.utf8)
        let backend = try JSONDecoder().decode(Backend.self, from: data)
        var search = URLRequest(url: URL(string: "/search?query=a%2Bb")!)
        search.setValue("provider-cookie", forHTTPHeaderField: "Cookie")
        search.setValue("media-session", forHTTPHeaderField: "X-Homelab-Media")
        let request = try backend.routed(search, service: .seerr)
        #expect(request.url?.absoluteString == "https://lab.example.org/v1/addons/seerr/search?query=a%2Bb")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer app-session")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "X-Homelab-Media") == "media-session")
        let shared = try backend.routed(search, service: .homelab)
        #expect(shared.url?.absoluteString == "https://lab.example.org/v1/search?query=a%2Bb")
        let disabled = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "seerr", with: "loki").utf8)
        let without = try JSONDecoder().decode(Backend.self, from: disabled)
        #expect(throws: URLError.self) { try without.routed(search, service: .seerr) }
        let external = URLRequest(url: URL(string: "https://provider.example.org/search")!)
        #expect(throws: URLError.self) { try backend.routed(external, service: .seerr) }
    }
}
