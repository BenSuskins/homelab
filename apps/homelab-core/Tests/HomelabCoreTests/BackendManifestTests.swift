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
        let usesBackend = true

        func send(_ request: GitHubRequest) async throws(GitHubFailure) -> Data {
            switch request {
            case .get("runs/update.yml?limit=1"):
                return Data(#"[{"identifier":3,"status":"running","url":"https://example.org","finishedAt":null}]"#.utf8)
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
        let client = GitHubClient(transport: BackendTransport())
        let run = try await client.latestRun(for: .update)
        let pulls = try await client.openPullRequests()
        #expect(run?.status == .running)
        #expect(pulls.first?.canMerge == true)
        try await client.dispatch(.update)
        try await client.cancelRun(identifier: 3)
        try await client.squashMerge(pullRequestNumber: 7)
    }
}
