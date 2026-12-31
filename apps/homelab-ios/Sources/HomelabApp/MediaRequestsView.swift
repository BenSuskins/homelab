import HomelabCore
import SwiftUI

struct MediaRequestsView: View {
    @Environment(MediaStore.self) private var media
    @State private var path = RequestsPage.path
    @State private var page: RequestsPage?
    @State private var sections: [RequestsPage.Section] = []
    @State private var next: String?
    @State private var failure: String?
    @State private var load: UUID?
    @State private var selection: RequestsPage.Request?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if media.isRestoring {
                    skeleton.skeleton("Restoring media session")
                } else if !media.isSignedIn {
                    EmptyState(title: "Media is signed out", message: "Return to Media to sign in.")
                } else {
                    if let failure { RequestFailure(message: failure) { await reload() } }
                    list
                }
            }
            .screenMargins()
        }
        .pushedScreen(page?.title ?? "Requests")
        .toolbar {
            if media.isSignedIn, let page, !page.filters.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { filterMenu(page) }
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
        let shown = sections.filter { !$0.requests.isEmpty }
        if shown.isEmpty {
            if load != nil || page == nil && failure == nil {
                skeleton.skeleton("Loading requests")
            } else if let empty = page?.empty, failure == nil {
                EmptyState(title: empty.title, message: empty.message, symbol: empty.symbol)
            }
        } else {
            ForEach(shown) { section in
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    SectionHeader(section.heading)
                    RowCard(dividerInset: Metrics.textInset(after: RequestRow.posterWidth)) {
                        ForEach(section.requests) { request in row(request) }
                    }
                }
            }
            if let next {
                Button("Load more requests") { Task { await fetch(next, appending: true) } }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .disabled(load != nil)
            }
        }
    }

    private func row(_ request: RequestsPage.Request) -> some View {
        Button { selection = request } label: {
            RequestRow(request: request, card: request.card.flatMap { media.cards[$0] })
        }
        .buttonStyle(.plain)
        .task(id: request.id) { await media.loadCard(for: request) }
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("On the way")
            SkeletonRows(count: 6)
        }
    }

    private func filterMenu(_ page: RequestsPage) -> some View {
        Menu {
            ForEach(page.filters) { filter in
                Picker(filter.label, selection: Binding(
                    get: { filter.selected },
                    set: { path = page.path(choosing: $0, for: filter.name) }
                )) {
                    ForEach(filter.options) { Text($0.label).tag($0.value) }
                }
            }
        } label: {
            Label("Filter", systemImage: page.filtered
                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .pickerStyle(.inline)
        .disabled(load != nil)
        .accessibilityValue(page.filtered ? "On" : "Off")
    }

    /// The page for this request, under whatever name and poster are known so far.
    private func title(for request: RequestsPage.Request) -> MediaTitle? {
        guard let path = request.path else { return nil }
        let card = request.card.flatMap { media.cards[$0] }
        return MediaTitle(path: path, title: card?.title ?? request.title, overview: card?.overview,
                          poster: card?.poster, badge: nil)
    }

    private func reload() async { await fetch(path, appending: false) }

    private func fetch(_ path: String, appending: Bool) async {
        let current = UUID()
        load = current
        failure = nil
        defer { if load == current { load = nil } }
        do {
            guard let latest = try await media.requestsPage(path), load == current else { return }
            sections = appending ? RequestsPage.join(sections, latest.sections) : latest.sections
            next = latest.next
            if !appending { page = latest }
        } catch {
            guard load == current else { return }
            failure = media.message(for: error)
        }
    }
}

/// The title and what it is waiting for, beside a small poster.
private struct RequestRow: View {
    static let posterWidth: CGFloat = 44

    @Environment(\.palette) private var palette
    let request: RequestsPage.Request
    let card: MediaTitle?

    var body: some View {
        HStack(spacing: Metrics.rowSpacing) {
            MediaArtwork(path: card?.poster, aspectRatio: 2.0 / 3, size: "w185")
                .frame(width: Self.posterWidth)
            VStack(alignment: .leading, spacing: 4) {
                Text(card?.title ?? request.title)
                    .font(Typeface.headline)
                    .foregroundStyle(palette.textPrimary)
                if let detail = request.detail {
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.color(forTone: request.tone ?? ""))
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            RowAccessory()
        }
        .cardRow()
        .accessibilityElement(children: .combine)
    }
}
