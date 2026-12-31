import HomelabCore
import SwiftUI

/// Finds copies of a title. Only administrators get a path to it.
struct CopiesSection: View {
    @Environment(\.palette) private var palette
    @State private var page: CopiesPage?
    @State private var failure: String?
    let path: String
    let media: MediaStore

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            if let page {
                SectionHeader(page.heading)
                if let notice = page.notice {
                    Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                }
                if let target = page.target { CopyRowView(row: target, media: media) }
                ForEach(page.downloads, id: \.title) { download in
                    CopyRowView(row: download, media: media)
                }
                ForEach(page.seasons) { season in
                    NavigationLink { SeasonCopiesView(season: season, media: media) } label: { label(season) }
                        .buttonStyle(.plain)
                }
            } else if let failure {
                RequestFailure(message: failure) { await load() }
            } else {
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    SectionHeader("Copies")
                    SkeletonActionRow()
                }
                .skeleton("Checking for copies")
            }
        }
        .task { await load() }
    }

    private func label(_ season: CopiesPage.Season) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(season.title).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                Text(season.detail).font(Typeface.caption).foregroundStyle(palette.textSecondary)
            }
            Spacer(minLength: 8)
            RowAccessory()
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func load() async {
        failure = nil
        do { page = try await media.copiesPage(path) ?? page }
        catch { failure = media.message(for: error) }
    }
}

private struct SeasonCopiesView: View {
    @Environment(\.palette) private var palette
    @State private var page: SeasonCopiesPage?
    @State private var failure: String?
    let season: CopiesPage.Season
    let media: MediaStore

    var body: some View {
        ScrollView {
            // Not lazy, so that a row keeps its result when it scrolls away.
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                if let failure { RequestFailure(message: failure) { await load() } }
                if let page {
                    if let notice = page.notice {
                        Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                    }
                    if page.episodes.isEmpty {
                        EmptyState(title: page.empty.title, message: page.empty.message, symbol: page.empty.symbol)
                    } else {
                        CopyRowView(row: page.target, media: media)
                        ForEach(Array(page.episodes.enumerated()), id: \.offset) { _, episode in
                            CopyRowView(row: episode, media: media)
                        }
                    }
                } else if failure == nil {
                    SkeletonActionRows().skeleton("Loading episodes")
                }
            }
            .screenMargins()
            .padding(.top, 8)
        }
        .navigationTitle(page?.title ?? season.title)
        .navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .task { if page == nil { await load() } }
    }

    private func load() async {
        failure = nil
        do { page = try await media.seasonPage(season.path) ?? page }
        catch { failure = media.message(for: error) }
    }
}

/// Every release on offer for one film, season or episode.
private struct ReleasesView: View {
    @Environment(\.palette) private var palette
    @State private var page: ReleasesPage?
    @State private var failure: String?
    /// Identifies the search, so that a new one doesn't inherit what the last one's rows show.
    @State private var search = UUID()
    let path: String
    let media: MediaStore

    /// The search is still running and has found nothing to show.
    private var isWaiting: Bool {
        guard let page else { return failure == nil }
        return failure == nil && page.releases.isEmpty && page.progress.next != nil
    }

    var body: some View {
        ScrollView {
            // Not lazy, so that a row keeps its result when it scrolls away.
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let failure {
                    RequestFailure(message: failure) { search = UUID() }
                } else if let progress = page?.progress {
                    ProgressLine(progress: progress)
                }
                if isWaiting { SkeletonActionRows().skeleton("Searching") }
                ForEach(Array((page?.releases ?? []).enumerated()), id: \.offset) { _, release in
                    CopyRowView(row: release, media: media)
                }
                .id(search)
            }
            .screenMargins()
            .padding(.top, 8)
        }
        .navigationTitle(page?.title ?? "Releases")
        .navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .task(id: search) { await load() }
    }

    private func load() async {
        failure = nil
        page = nil
        do {
            try await media.browse(path) { page = $0 }
        } catch {
            if !Task.isCancelled { failure = media.message(for: error) }
        }
    }
}

struct ProgressLine: View {
    @Environment(\.palette) private var palette
    let progress: ScreenProgress

    var body: some View {
        HStack(spacing: 8) {
            if progress.next != nil { ProgressView() }
            Text(progress.message)
                .font(Typeface.caption)
                .foregroundStyle(palette.color(forTone: progress.tone ?? ""))
        }
    }
}

/// One thing to search for or download, and what came of it.
struct CopyRowView: View {
    @Environment(\.palette) private var palette
    @State private var progress: ScreenProgress?
    @State private var failure: String?
    @State private var isSearching = false
    @State private var confirmation = PendingConfirmation()
    let row: CopyRow
    let media: MediaStore
    /// Hears about the progress too, for a list that drops the row before the work ends.
    var onProgress: (ScreenProgress) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                if let detail = row.detail {
                    Text(detail).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                }
                ForEach(row.notes ?? [], id: \.self) { note in
                    Text(note).font(Typeface.caption).foregroundStyle(palette.warning)
                }
            }
            if let failure {
                Text(failure).font(Typeface.caption).foregroundStyle(palette.negative)
            } else if let progress {
                ProgressLine(progress: progress)
            }
            // Below the text, so that long release names keep the full width.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirms($confirmation) { action in Task { await search(action) } }
    }

    @ViewBuilder private var buttons: some View {
        if let action = row.action { button(action) }
        if let browse = row.browse, let path = browse.path {
            NavigationLink {
                ReleasesView(path: path, media: media)
            } label: {
                Label(browse.label, systemImage: browse.symbol ?? "list.bullet")
            }
            .buttonStyle(.homelabCompact)
            .accessibilityLabel("\(browse.label), \(row.title)")
        }
    }

    private func button(_ action: ScreenAction) -> some View {
        Button {
            if action.confirm == nil { Task { await search(action) } } else { confirmation.first = action }
        } label: {
            Label(action.label, systemImage: action.symbol ?? "magnifyingglass")
        }
        .buttonStyle(.homelabCompact)
        .disabled(action.isDisabled || isSearching)
        .accessibilityLabel("\(action.label), \(row.title)")
    }

    private func search(_ action: ScreenAction) async {
        isSearching = true
        failure = nil
        progress = nil
        defer { isSearching = false }
        do {
            try await media.follow(action) {
                progress = $0
                onProgress($0)
            }
        } catch {
            failure = media.message(for: error)
        }
    }
}
