import HomelabCore
import SwiftUI

struct MediaRequestsView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var path = RequestsPage.path
    @State private var page: RequestsPage?
    @State private var requests: [RequestsPage.Request] = []
    @State private var next: String?
    @State private var failure: String?
    @State private var load: UUID?
    @State private var selection: RequestsPage.Request?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                if media.isRestoring {
                    SkeletonGrid().skeleton("Restoring media session")
                } else if !media.isSignedIn {
                    EmptyState(title: "Media is signed out", message: "Return to Media to sign in.")
                } else {
                    ForEach(page?.filters ?? []) { filter in picker(filter) }
                    if let failure { RequestFailure(message: failure) { await reload() } }
                    list
                }
            }
            .screenMargins()
        }
        .pushedScreen(page?.title ?? "Your requests")
        .toolbar {
            if media.isSignedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Refresh requests", systemImage: "arrow.clockwise") { Task { await reload() } }
                        .disabled(load != nil)
                }
            }
        }
        // Before the sheet, which would otherwise refresh when pulled down.
        .refreshable { await reload() }
        .sheet(item: $selection, onDismiss: { Task { await reload() } }) { request in
            NavigationStack {
                MediaDetailView(title: title(for: request), name: request.title, media: media, status: request.status)
            }
            .presentationDetents([.large])
        }
        .task(id: path) { await reload() }
    }

    @ViewBuilder private var list: some View {
        if requests.isEmpty {
            if load != nil || page == nil && failure == nil {
                SkeletonGrid().skeleton("Loading requests")
            } else if let empty = page?.empty, failure == nil {
                EmptyState(title: empty.title, message: empty.message, symbol: empty.symbol)
            }
        } else {
            LazyVGrid(columns: posterColumns(for: textSize), alignment: .leading, spacing: 20) {
                ForEach(requests) { request in
                    Button { selection = request } label: {
                        RequestPosterTile(request: request, card: request.card.flatMap { media.cards[$0] })
                    }
                    .buttonStyle(.plain)
                    .task(id: request.id) { await media.loadCard(for: request) }
                }
            }
            if let next {
                Button("Load more requests") { Task { await fetch(next, appending: true) } }
                    .disabled(load != nil)
            }
        }
    }

    @ViewBuilder
    private func picker(_ filter: ScreenFilter) -> some View {
        let choice = Picker(filter.label, selection: Binding(
            get: { filter.selected },
            set: { value in if let page { path = page.path(choosing: value, for: filter.name) } }
        )) {
            ForEach(filter.options, id: \.value) { Text($0.label).tag($0.value) }
        }
        .disabled(load != nil)
        if filter.isMenu { choice.pickerStyle(.menu) } else { choice.pickerStyle(.segmented) }
    }

    /// The page for this request, under whatever name and poster are known so far.
    private func title(for request: RequestsPage.Request) -> MediaTitle? {
        guard let path = request.path else { return nil }
        let card = request.card.flatMap { media.cards[$0] }
        return MediaTitle(path: path, title: card?.title ?? request.title, overview: card?.overview,
                          poster: card?.poster, badge: request.badge)
    }

    private func reload() async { await fetch(path, appending: false) }

    private func fetch(_ path: String, appending: Bool) async {
        let current = UUID()
        load = current
        failure = nil
        defer { if load == current { load = nil } }
        do {
            guard let latest = try await media.requestsPage(path), load == current else { return }
            var updated = appending ? requests : []
            var seen = Set(updated.map(\.id))
            updated.append(contentsOf: latest.requests.filter { seen.insert($0.id).inserted })
            requests = updated
            next = latest.next
            if !appending { page = latest }
        } catch {
            guard load == current else { return }
            failure = media.message(for: error)
        }
    }
}

struct RequestStatusRow: View {
    @Environment(\.palette) private var palette
    let status: RequestStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { badges }
                VStack(alignment: .leading, spacing: 8) { badges }
            }
            if let transfer = status.transfer {
                Text(transfer)
                    .font(Typeface.caption.monospacedDigit())
                    .foregroundStyle(palette.textSecondary)
            }
            if let progress = status.progress {
                ProgressView(value: progress)
                    .tint(palette.inProgress)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var badges: some View {
        ForEach(Array(status.badges.enumerated()), id: \.offset) { _, badge in
            ComponentPill(component: badge)
        }
    }
}
