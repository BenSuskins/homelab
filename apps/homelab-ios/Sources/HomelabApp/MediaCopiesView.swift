import HomelabCore
import SwiftUI

/// Finds copies of a film or a whole series. Only administrators get a path to it.
struct CopiesView: View {
    @State private var page: CopiesPage
    @State private var failure: String?
    let path: String
    let media: MediaStore

    init(path: String, page: CopiesPage, media: MediaStore) {
        self.path = path
        self.media = media
        _page = State(initialValue: page)
    }

    var body: some View {
        CopiesScreen(title: page.label) {
            if let failure { RequestFailure(message: failure) { await load() } }
            if let notice = page.notice { CopiesNote(text: notice) }
            if let target = page.target { SearchButtons(target: target, media: media) }
            if !page.downloads.isEmpty {
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    SectionHeader(page.downloadsHeading)
                    ForEach(page.downloads) { DeliveryCard(delivery: $0, media: media) }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        failure = nil
        do { page = try await media.copiesPage(path) ?? page }
        catch { failure = media.message(for: error) }
    }
}

struct SeasonCopiesView: View {
    @State private var page: SeasonCopiesPage?
    @State private var failure: String?
    /// The path of the releases to open.
    @State private var browsing: String?
    let season: CopiesPage.Season
    let media: MediaStore

    var body: some View {
        CopiesScreen(title: page?.title ?? season.title) {
            if let failure { RequestFailure(message: failure) { await load() } }
            if let page {
                if let notice = page.notice { CopiesNote(text: notice) }
                if page.episodes.isEmpty {
                    EmptyState(title: page.empty.title, message: page.empty.message, symbol: page.empty.symbol)
                } else {
                    SearchButtons(target: page.target, media: media)
                    RowCard {
                        ForEach(page.episodes) { episode in
                            EpisodeRow(episode: episode, media: media) { browsing = $0 }
                        }
                    }
                }
            } else if failure == nil {
                SkeletonRows(hasIcon: false).skeleton("Loading episodes")
            }
        }
        .navigationDestination(item: $browsing) { ReleasesView(path: $0, media: media) }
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
    @State private var page: ReleasesPage?
    @State private var failure: String?
    @State private var showsRejected = false
    /// Identifies the search, so that a new one doesn't inherit what the last one's rows show.
    @State private var search = UUID()
    let path: String
    let media: MediaStore

    private var isSearching: Bool { failure == nil && page?.progress.next != nil }

    /// The search is still running and has found nothing to show.
    private var isWaiting: Bool {
        guard let page else { return failure == nil }
        return isSearching && page.releases.isEmpty && page.rejected == nil
    }

    var body: some View {
        CopiesScreen(title: page?.title ?? "Releases") {
            if let failure {
                RequestFailure(message: failure) { search = UUID() }
            } else if isSearching, let progress = page?.progress {
                ProgressLine(progress: progress)
            }
            if isWaiting { SkeletonRows(count: 6, hasIcon: false).skeleton("Searching") }
            if let page {
                if !page.releases.isEmpty { RowCard { rows(page.releases) }.id(search) }
                if let rejected = page.rejected { rejections(rejected).id("rejected \(search)") }
                if !isSearching && failure == nil { ProgressLine(progress: page.progress) }
            }
        }
        .task(id: search) { await load() }
    }

    private func rows(_ releases: [CopyRow]) -> some View {
        // Two sources can offer a release under one name.
        ForEach(Array(releases.enumerated()), id: \.offset) { _, release in
            ReleaseRow(release: release, media: media)
        }
    }

    private func rejections(_ rejected: ReleasesPage.Rejected) -> some View {
        RowCard {
            Button { withAnimation(.snappy) { showsRejected.toggle() } } label: {
                ValueRow(title: rejected.heading, value: rejected.count, accessory: .unfold)
            }
            .buttonStyle(.plain)
            .accessibilityHint(showsRejected ? "Hides them" : "Shows them")
            if showsRejected { rows(rejected.releases) }
        }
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

/// A finished download that couldn't be added to the library, with the reasons.
struct StuckDownloadView: View {
    @Environment(\.palette) private var palette
    @State private var work = CopyWork()
    let row: CopyRow
    let media: MediaStore

    var body: some View {
        CopiesScreen(title: row.title) {
            VStack(alignment: .leading, spacing: 8) {
                if let detail = row.detail {
                    Text(detail).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                }
                if let name = row.name { CopiesNote(text: name) }
            }
            if let notes = row.notes, !notes.isEmpty {
                RowCard {
                    ForEach(notes, id: \.self) { note in
                        Text(note).font(Typeface.body).foregroundStyle(palette.textPrimary).cardRow()
                    }
                }
            }
            if let action = row.action {
                Button { work.tap(action, with: media) } label: {
                    Label(action.label, systemImage: action.symbol ?? "magnifyingglass")
                }
                .buttonStyle(.homelabProminent)
                .disabled(action.isDisabled || work.isRunning)
            }
            CopyWorkLine(work: work)
        }
        .confirms(work, with: media)
    }
}

// MARK: Rows

/// Looks for a copy of something, automatically or by choosing.
private struct SearchButtons: View {
    @Environment(\.palette) private var palette
    @State private var work = CopyWork()
    let target: CopyRow
    let media: MediaStore

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            Text(target.title).font(Typeface.headline).foregroundStyle(palette.textPrimary)
            if let action = target.action {
                Button { work.tap(action, with: media) } label: {
                    Label(action.label, systemImage: action.symbol ?? "magnifyingglass")
                }
                .buttonStyle(.homelabProminent)
                .disabled(action.isDisabled || work.isRunning)
            }
            if let browse = target.browse, let path = browse.path {
                NavigationLink { ReleasesView(path: path, media: media) } label: {
                    Label(browse.label, systemImage: browse.symbol ?? "list.bullet")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.homelabCompact)
            }
            CopyWorkLine(work: work)
        }
        .confirms(work, with: media)
    }
}

private struct EpisodeRow: View {
    @Environment(\.palette) private var palette
    @State private var work = CopyWork()
    let episode: SeasonCopiesPage.Episode
    let media: MediaStore
    let browse: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if episode.action == nil && episode.browse == nil {
                label
            } else {
                Menu { choices } label: { label }
                    .buttonStyle(.plain)
                    .disabled(work.isRunning)
            }
            if !work.isIdle {
                CopyWorkLine(work: work)
                    .padding(.horizontal, Metrics.cardPadding)
                    .padding(.bottom, Metrics.rowPadding)
            }
        }
        .confirms(work, with: media)
    }

    @ViewBuilder private var choices: some View {
        if let action = episode.action {
            Button(action.label, systemImage: action.symbol ?? "magnifyingglass") { work.tap(action, with: media) }
                .disabled(action.isDisabled)
        }
        if let releases = episode.browse, let path = releases.path {
            Button(releases.label, systemImage: releases.symbol ?? "list.bullet") { browse(path) }
        }
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.rowSpacing) {
            Text(episode.number)
                .font(Typeface.caption.monospacedDigit())
                .foregroundStyle(palette.textTertiary)
                .frame(minWidth: 24, alignment: .leading)
            Text(episode.title)
                .font(Typeface.body)
                .foregroundStyle(palette.textPrimary)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            RowValue(episode.state)
        }
        .cardRow()
        .accessibilityElement(children: .combine)
    }
}

/// A release on offer. Tapping it shows its whole name and where it came from.
private struct ReleaseRow: View {
    @State private var work = CopyWork()
    @State private var isExpanded = false
    let release: CopyRow
    let media: MediaStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: Metrics.rowSpacing) {
                Button { withAnimation(.snappy) { isExpanded.toggle() } } label: {
                    CopyText(row: release, isExpanded: isExpanded)
                }
                .buttonStyle(.plain)
                .accessibilityHint(isExpanded ? "Hides the details" : "Shows the details")
                if let action = release.action { download(action) }
            }
            if !work.isIdle { CopyWorkLine(work: work) }
        }
        .cardRow()
        .confirms(work, with: media)
    }

    private func download(_ action: ScreenAction) -> some View {
        IconButton(symbol: action.symbol ?? "arrow.down", label: "\(action.label), \(release.title)",
                   isEnabled: !action.isDisabled && !work.isRunning) {
            work.tap(action, with: media)
        }
    }
}

/// A release on its way.
private struct DeliveryCard: View {
    @State private var work = CopyWork()
    let delivery: CopyRow
    let media: MediaStore

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: Metrics.rowSpacing) {
                    CopyText(row: delivery, isExpanded: true)
                    if let action = delivery.action {
                        MoreMenu(label: "Actions for \(delivery.title)") {
                            Button(action.label, systemImage: action.symbol ?? "nosign", role: .destructive) {
                                work.tap(action, with: media)
                            }
                            .disabled(action.isDisabled)
                        }
                        .disabled(work.isRunning)
                    }
                }
                if !work.isIdle { CopyWorkLine(work: work) }
            }
        }
        .confirms(work, with: media)
    }
}

private struct CopyText: View {
    @Environment(\.palette) private var palette
    let row: CopyRow
    let isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.title).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                if let aside = row.aside {
                    Text(aside).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                }
            }
            if let detail = row.detail {
                Text(detail).font(Typeface.caption).foregroundStyle(palette.textSecondary)
            }
            if let name = row.name, name != row.title {
                Text(name)
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(isExpanded ? nil : 1)
                    .truncationMode(.middle)
            }
            if isExpanded, let more = row.more {
                Text(more).font(Typeface.footnote).foregroundStyle(palette.textTertiary)
            }
            ForEach(row.notes ?? [], id: \.self) { note in
                Text(note).font(Typeface.caption).foregroundStyle(palette.warning)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: Shared parts

/// A page in the sheet of a title, or one of Downloads.
private struct CopiesScreen<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            // Not lazy, so that a row keeps its result when it scrolls away.
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) { content() }
                .screenMargins()
        }
        .pushedScreen(title)
    }
}

private struct CopiesNote: View {
    @Environment(\.palette) private var palette
    let text: String

    var body: some View {
        Text(text).font(Typeface.caption).foregroundStyle(palette.textSecondary)
    }
}

/// Work that a row started on the server, and what came of it.
@Observable @MainActor
private final class CopyWork {
    private(set) var progress: ScreenProgress?
    private(set) var failure: String?
    private(set) var isRunning = false
    var confirmation = PendingConfirmation()

    var isIdle: Bool { progress == nil && failure == nil }

    func tap(_ action: ScreenAction, with media: MediaStore) {
        if action.confirm == nil { start(action, with: media) } else { confirmation.first = action }
    }

    func start(_ action: ScreenAction, with media: MediaStore) {
        guard !isRunning else { return }
        isRunning = true
        failure = nil
        progress = nil
        Task {
            defer { isRunning = false }
            do { try await media.follow(action) { progress = $0 } }
            catch { failure = media.message(for: error) }
        }
    }
}

private struct CopyWorkLine: View {
    @Environment(\.palette) private var palette
    let work: CopyWork

    var body: some View {
        if let failure = work.failure {
            Text(failure).font(Typeface.caption).foregroundStyle(palette.negative)
        } else if let progress = work.progress {
            ProgressLine(progress: progress)
        }
    }
}

extension View {
    fileprivate func confirms(_ work: CopyWork, with media: MediaStore) -> some View {
        confirms(Bindable(work).confirmation) { work.start($0, with: media) }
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

/// The less common actions for one item.
struct MoreMenu<Choices: View>: View {
    @Environment(\.palette) private var palette
    let label: String
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        Menu { choices() } label: {
            Image(systemName: "ellipsis")
                .font(Typeface.body.weight(.semibold))
                .foregroundStyle(palette.textSecondary)
                .frame(width: Metrics.touchTarget, height: Metrics.touchTarget)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}
