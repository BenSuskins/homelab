import HomelabCore
import SwiftUI

/// Uses its own GitHub credential. Never forwards a server token to GitHub.
struct RecoveryView: View {
    let backend: Backend
    private let store = KeychainTokenStore(account: "github-recovery")
    @State private var grant: DeviceCodeGrant?
    @State private var connected = false
    @State private var busy = false
    @State private var status = ""
    @State private var selected = ""
    @State private var inputs = ""
    @State private var workflows: [String] = []
    @State private var checked: String?
    @State private var confirm = false

    var body: some View {
        Form {
            Section("Direct GitHub connection") {
                Text(backend.manifest.repository?.slug ?? "")
                Text("Uses your personal GitHub permissions. Check recent runs before starting a workflow.")
                if let grant {
                    Text(grant.userCode).font(.title.monospaced()).textSelection(.enabled)
                    Link("Authorize on GitHub", destination: grant.verificationURL)
                } else if !connected {
                    Button("Connect GitHub") { Task { await connect() } }.disabled(busy)
                } else {
                    Button("Disconnect GitHub", role: .destructive) {
                        Task {
                            try? await store.clear()
                            connected = false
                            checked = nil
                        }
                    }.disabled(busy)
                }
            }
            if connected {
                Section("Actions") {
                    Picker("Workflow", selection: $selected) {
                        ForEach(workflows, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Inputs as JSON, e.g. {\"target\":\"test\"}", text: $inputs, axis: .vertical)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("Refresh status") { Task { await refresh() } }
                    Button("Run workflow") { confirm = true }
                        .disabled(selected.isEmpty || checked != selected)
                }.disabled(busy)
            }
            if busy { ProgressView() }
            if !status.isEmpty { Text(status) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Actions recovery")
        .task {
            connected = await store.token() != nil
            if connected { await refresh() }
        }
        .onChange(of: selected) { _, value in
            if checked != value { checked = nil; status = "" }
        }
        .confirmationDialog("Run \(selected) directly on GitHub?", isPresented: $confirm) {
            Button("Run on GitHub") { Task { await dispatch() } }
        }
    }

    private func connect() async {
        guard !busy else { return }
        busy = true
        defer { busy = false; grant = nil }
        let flow = DeviceFlow(clientID: HomelabConfiguration.iOS.gitHubClientID)
        do {
            let code = try await flow.requestCode()
            grant = code
            let token = try await flow.awaitToken(for: code)
            try await store.save(token)
            connected = true
            await refresh()
        } catch { status = "GitHub authorization failed." }
    }

    private func refresh() async {
        guard let repo = backend.manifest.repository else { return }
        busy = true
        checked = nil
        defer { busy = false }
        struct Listing: Decodable {
            struct Entry: Decodable { let path: String; let state: String }
            let workflows: [Entry]
        }
        do {
            let transport = URLSessionTransport(tokens: store, session: Backend.network)
            var active = Set<String>()
            var page = 1
            while !Task.isCancelled {
                let data = try await transport.send(.get("repos/\(repo.slug)/actions/workflows?per_page=100&page=\(page)"))
                let listing = try JSONDecoder().decode(Listing.self, from: data)
                for entry in listing.workflows where entry.state == "active" { active.insert(entry.path) }
                if listing.workflows.count < 100 { break }
                page += 1
            }
            workflows = backend.manifest.workflows.map(\.fileName).filter { name in
                active.contains(".github/workflows/" + name)
            }
            if !workflows.contains(selected) { selected = workflows.first ?? "" }
            guard let workflow = DispatchableWorkflow(rawValue: selected) else {
                status = "No configured workflows available."
                return
            }
            let client = GitHubClient(transport: transport, repository: repo)
            let run = try await client.latestRun(for: workflow)
            status = run.map { "Latest run #\($0.identifier) · \($0.status)" } ?? "No runs yet."
            checked = selected
        } catch { status = "Could not verify the latest GitHub run." }
    }

    private func dispatch() async {
        guard backend.manifest.isAdmin, !busy, checked == selected, workflows.contains(selected),
              let repo = backend.manifest.repository else { return }
        busy = true
        defer { busy = false }
        guard let token = await store.token() else { connected = false; return }
        guard let fields = try? JSONDecoder().decode([String: String].self, from: Data((inputs.isEmpty ? "{}" : inputs).utf8)) else {
            status = "Use a JSON object with string values."
            return
        }
        guard await BiometricWriteAuthorisation().authorise(reason: "Run \(selected) on GitHub") else { return }
        checked = nil
        do {
            let root = URL(string: "https://api.github.com")!
            var request = URLRequest(url: root.appendingPathComponent("repos/\(repo.slug)/actions/workflows/\(selected)/dispatches"))
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: ["ref": repo.defaultBranch, "inputs": fields])
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (_, response) = try await Backend.network.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            status = "Dispatch accepted. Refresh to check the run."
        } catch { status = "Dispatch unconfirmed. Check GitHub before trying again." }
    }
}
