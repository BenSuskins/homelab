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
    @State private var apiKey = ""
    @State private var removal: Torrent?
    @State private var deletion: Torrent?
    @State private var restored = false
    @State private var limits: DownloadClient.Limits?
    @State private var bulk: DownloadClient.QueueAction?
    @State private var editing: LimitEdit?

    private enum Change {
        case torrent(DownloadClient.Action, Torrent)
        case queue(DownloadClient.QueueAction)
        case turtle(Bool)
        case limit(LimitEdit, Int)
    }

    private struct LimitEdit: Identifiable {
        let id = UUID()
        let direction: DownloadClient.Direction
        let limits: DownloadClient.Limits
    }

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
                    controls
                    if items.isEmpty && !busy && message == nil { Text("No downloads") }
                    ForEach(items) { item in row(item) }
                } else if restored {
                    Card {
                        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                            Text("Connect to qBittorrent").font(Typeface.headline)
                            Text("Copy the API key from qBittorrent → Options → WebUI. It will be saved in this device’s Keychain.")
                                .font(Typeface.caption)
                                .foregroundStyle(palette.textSecondary)
                            SecureField("API key", text: $apiKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("Connect") {
                                busy = true
                                Task { await connect() }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(apiKey.isEmpty)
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
        .sheet(item: $editing) { edit in
            LimitEditor(edit: edit) { value in
                Task { await refresh(action: .limit(edit, value)) }
            }
        }
        .refreshable { await refresh() }
        .task(id: phase) {
            guard phase == .active else { return }
            if !restored {
                do {
                    if let saved = try await DownloadClient.APIKey.restore(from: media.downloadTokens) {
                        client = DownloadClient(key: saved)
                    }
                } catch { message = "Could not read the saved qBittorrent API key." }
                restored = true
            }
            while !Task.isCancelled {
                if editing == nil && bulk == nil && removal == nil && deletion == nil {
                    await refresh()
                }
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
    }

    private func presented<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private var controls: some View {
        Card {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                HStack {
                    Button { bulk = .pause } label: { Label("Pause all", systemImage: "pause.fill") }
                        .disabled(!items.contains { !$0.stopped })
                    Spacer()
                    Button { bulk = .resume } label: { Label("Resume all", systemImage: "play.fill") }
                        .disabled(!items.contains { $0.stopped })
                }
                .buttonStyle(.bordered)
                .confirmationDialog("Change the whole queue?", isPresented: presented($bulk),
                                    titleVisibility: .visible, presenting: bulk) { action in
                    Button(action == .pause ? "Pause all" : "Resume all") {
                        Task { await refresh(action: .queue(action)) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { action in
                    Text(action == .pause
                         ? "Pause every torrent on this server, including uploads and seeds."
                         : "Resume every torrent on this server, including manually paused torrents.")
                }
                Divider()
                if let limits {
                    Toggle(isOn: Binding(get: { limits.turtle }, set: { enabled in
                        Task { await refresh(action: .turtle(enabled)) }
                    })) {
                        Label("Turtle mode", systemImage: "tortoise.fill")
                            .font(Typeface.headline)
                    }
                    Text(limits.turtle ? "Alternative speed limits" : "Normal speed limits")
                        .font(Typeface.caption).foregroundStyle(palette.textSecondary)
                    limitButton(.download, limits)
                    limitButton(.upload, limits)
                } else if !busy {
                    Text("Speed limits unavailable. Pull to refresh.")
                        .font(Typeface.caption).foregroundStyle(palette.textSecondary)
                }
            }
        }
    }

    private func limitButton(_ direction: DownloadClient.Direction, _ limits: DownloadClient.Limits) -> some View {
        Button {
            editing = LimitEdit(direction: direction, limits: limits)
        } label: {
            HStack {
                Text(direction == .download ? "Download" : "Upload")
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Text(limits.label(direction)).monospacedDigit()
                Image(systemName: "chevron.right").font(Typeface.footnote)
            }
            .frame(minHeight: 44)
        }
    }

    private struct LimitEditor: View {
        @Environment(\.dismiss) private var dismiss
        let edit: LimitEdit
        let save: (Int) -> Void
        @State private var input = ""

        private var value: Int? {
            guard let kib = Int(input), DownloadClient.validLimit(kib) else { return nil }
            return kib
        }

        var body: some View {
            NavigationStack {
                VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    Text(edit.limits.turtle ? "Turtle mode" : "Normal mode").font(Typeface.headline)
                    Text("Current limit · \(edit.limits.label(edit.direction))").font(Typeface.caption)
                    HStack {
                        TextField("New limit", text: $input)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                        Text("KiB/s")
                    }
                    Text("Applies to the entire server. Enter 0 for unlimited.").font(Typeface.caption)
                    if !input.isEmpty && value == nil {
                        Text("Enter a whole number from 0 to 2,097,151.").font(Typeface.caption)
                    }
                    Spacer()
                }
                .padding(Metrics.gutter)
                .screenBackground()
                .navigationTitle(edit.direction == .download ? "Download limit" : "Upload limit")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            guard let value else { return }
                            dismiss()
                            save(value)
                        }.disabled(value == nil)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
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
            guard let key = DownloadClient.APIKey(apiKey) else {
                message = "Copy the full 32-character key beginning with qbt_ using the copy button."
                return
            }
            let candidate = DownloadClient(key: key)
            let downloads = try await candidate.list()
            guard media.isSignedIn else { return }
            try await key.save(to: media.downloadTokens)
            apiKey = ""
            items = downloads
            client = candidate
            limits = try? await candidate.limits()
            message = nil
        } catch DownloadClient.Failure.route {
            message = "The private qBittorrent API route is unavailable. Check the Traefik configuration."
        } catch DownloadClient.Failure.unauthorized {
            message = "qBittorrent rejected the API key. Copy the current key from WebUI."
        } catch DownloadClient.Failure.forbidden {
            message = "Access denied. Check your private network connection and qBittorrent permissions."
        } catch is KeychainFailure {
            message = "Could not save your qBittorrent API key in Keychain."
        } catch {
            message = "Could not load downloads. Check your private network connection."
        }
    }

    private func disconnect() async {
        client = nil
        limits = nil
        items = []
        do {
            try await media.downloadTokens.clear()
            message = nil
        } catch { message = "Could not clear the saved API key." }
    }

    private func perform(_ action: DownloadClient.Action, _ item: Torrent) {
        Task { await refresh(action: .torrent(action, item)) }
    }

    private func refresh(action: Change? = nil) async {
        guard let client, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            switch action {
            case .torrent(let command, let item): try await client.perform(command, on: item)
            case .queue(let command): try await client.performAll(command)
            case .turtle(let enabled): try await client.setTurtleMode(enabled)
            case .limit(let edit, let value):
                try await client.setLimit(edit.direction, kib: value, turtle: edit.limits.turtle)
            case nil: break
            }
            // A missing speed route must not prevent the queue from loading.
            async let settings = try? client.limits()
            items = try await client.list()
            limits = await settings
            message = nil
        } catch DownloadClient.Failure.modeChanged {
            limits = try? await client.limits()
            message = "Speed mode changed. Check the current limits and try again."
        } catch DownloadClient.Failure.unauthorized {
            await disconnect()
            message = "The saved API key was rejected. Enter the current key from qBittorrent."
        } catch DownloadClient.Failure.forbidden {
            message = "Access denied. Check your private network connection and qBittorrent permissions."
        } catch DownloadClient.Failure.route {
            message = "The private qBittorrent API route is unavailable."
        } catch {
            if !Task.isCancelled {
                message = action == nil ? "Refresh failed. Showing last reading." : "Could not verify the action. Refresh before retrying."
            }
        }
    }
}
