import HomelabCore
import SwiftUI

struct DownloadsView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var phase
    @State private var client: DownloadClient?
    @State private var items: [Torrent] = []
    @State private var busy = false
    @State private var message: String?
    @State private var username = ""
    @State private var password = ""
    @State private var removal: Torrent?
    @State private var deletion: Torrent?
    @State private var restored = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                if let message {
                    Text(message).font(Typeface.caption).foregroundStyle(palette.warning)
                }
                if client != nil {
                    HStack {
                        Text("qBittorrent").font(Typeface.headline)
                        Spacer()
                        Button("Disconnect") { Task { await disconnect() } }
                    }
                    if items.isEmpty && !busy && message == nil { Text("No downloads") }
                    ForEach(items) { item in row(item) }
                } else if restored {
                    Card {
                        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                            Text("Sign in to qBittorrent").font(Typeface.headline)
                            Text("Use your qBittorrent Web UI credentials on the private network. They’ll be saved in this device’s Keychain.")
                                .font(Typeface.caption)
                                .foregroundStyle(palette.textSecondary)
                            TextField("Username", text: $username)
                                .textContentType(.username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Divider()
                            SecureField("Password", text: $password)
                                .textContentType(.password)
                            Button("Connect") {
                                busy = true
                                Task { await connect() }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(username.isEmpty || password.isEmpty)
                        }
                    }
                }
                if busy { ProgressView() }
            }
            .disabled(busy)
            .padding(Metrics.gutter)
        }
        .navigationTitle("Downloads")
        .screenBackground()
        .confirmationDialog("Remove download?", isPresented: presented($removal), presenting: removal) { item in
            Button("Remove and keep files", role: .destructive) { perform(.remove, item) }
            Button("Remove and delete files…", role: .destructive) { deletion = item }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.name) }
        .alert("Permanently delete files?", isPresented: presented($deletion), presenting: deletion) { item in
            Button("Delete files", role: .destructive) { perform(.deleteFiles, item) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Remove \($0.name) and its downloaded files from the server. This cannot be undone.") }
        .refreshable { await refresh() }
        .task(id: phase) {
            guard phase == .active else { return }
            if !restored {
                do {
                    if let saved = try await DownloadClient.Credentials.restore(from: media.downloadTokens) {
                        client = DownloadClient(credentials: saved)
                    }
                } catch { message = "Could not read the saved qBittorrent sign-in." }
                restored = true
            }
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
    }

    private func presented(_ item: Binding<Torrent?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func row(_ item: Torrent) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(item.name).font(Typeface.headline).lineLimit(3)
                    Spacer()
                    Menu {
                        Button(item.stopped ? "Resume" : "Pause") {
                            perform(item.stopped ? .resume : .pause, item)
                        }
                        if item.problem {
                            Button(item.state == "stalledDL" ? "Retry tracker" : "Recheck files") {
                                perform(.retry, item)
                            }
                        }
                        Button("Remove…", role: .destructive) { removal = item }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Actions for \(item.name)")
                }
                ProgressView(value: item.progress)
                    .tint(item.problem ? palette.warning : palette.inProgress)
                Text(item.progress.formatted(.percent) + " · " + item.detail)
                    .font(Typeface.caption).foregroundStyle(palette.textSecondary)
                if let status = item.libraryStatus(in: media.requestSummaryRequests ?? []) {
                    Text("Last Seerr reading · \(status)").font(Typeface.footnote)
                }
            }
        }
    }

    private func connect() async {
        defer { busy = false }
        do {
            let credentials = DownloadClient.Credentials(username: username, password: password)
            let candidate = DownloadClient(credentials: credentials)
            let downloads = try await candidate.list()
            guard media.isSignedIn else { return }
            try await credentials.save(to: media.downloadTokens)
            password = ""
            username = ""
            items = downloads
            client = candidate
            message = nil
        } catch DownloadClient.Failure.route {
            message = "The private qBittorrent API route is unavailable. Check the Traefik configuration."
        } catch DownloadClient.Failure.signIn {
            message = "Sign-in failed. Check your qBittorrent credentials and private network access."
        } catch is KeychainFailure {
            message = "Could not save your qBittorrent sign-in in Keychain."
        } catch {
            message = "Could not load downloads. Check your private network connection."
        }
    }

    private func disconnect() async {
        client = nil
        items = []
        do {
            try await media.downloadTokens.clear()
            message = nil
        } catch { message = "Could not clear the saved session." }
    }

    private func perform(_ action: DownloadClient.Action, _ item: Torrent) {
        Task { await refresh(action: (action, item)) }
    }

    private func refresh(action: (DownloadClient.Action, Torrent)? = nil) async {
        guard let client, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if let (command, item) = action { try await client.perform(command, on: item) }
            items = try await client.list()
            message = nil
        } catch DownloadClient.Failure.signIn {
            await disconnect()
            message = "qBittorrent rejected the saved sign-in. Check your credentials and network."
        } catch DownloadClient.Failure.expired {
            message = "Session expired. Refresh the queue before retrying the action."
        } catch DownloadClient.Failure.route {
            message = "The private qBittorrent API route is unavailable."
        } catch {
            if !Task.isCancelled {
                message = action == nil ? "Refresh failed. Showing last reading." : "Could not verify the action. Refresh before retrying."
            }
        }
    }
}
