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
                     "tabs":{"home":[{"view":"media.my_requests","options":{"limit":3,"hide_when_empty":false}}]},"widgets":[]}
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
        #expect(manifest.placement("media.my_requests")?.options?.limit == 3)
        #expect(manifest.placement("media.my_requests")?.options?.hide_when_empty == false)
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
        let request = try backend.routed(search)
        #expect(request.url?.absoluteString == "https://lab.example.org/v1/search?query=a%2Bb")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer app-session")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "X-Homelab-Media") == "media-session")
        let external = URLRequest(url: URL(string: "https://provider.example.org/search")!)
        #expect(throws: URLError.self) { try backend.routed(external) }
    }
}
