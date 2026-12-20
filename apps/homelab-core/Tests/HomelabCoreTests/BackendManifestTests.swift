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
          "layout": {"tabs":{"home":[{"view":"github.activity","options":{"limit":3,"show_duration":false}}]},"widgets":[]}
        }
        """.utf8)
        let manifest = try JSONDecoder().decode(BackendManifest.self, from: data)
        #expect(!manifest.isAdmin)
        #expect(manifest.repository?.slug == "example/ops")
        #expect(manifest.repository?.defaultBranch == "prod")
        #expect(manifest.workflows.map(\.fileName) == ["restart.yaml"])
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
}
