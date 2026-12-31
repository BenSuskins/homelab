import HomelabCore
import SwiftUI

struct MediaDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var page: TitlePage?
    @State private var hasLoaded = false
    @State private var copies: CopiesPage?
    @State private var copiesFailure: String?
    /// The request being made or edited.
    @State private var form: OrderForm?
    @State private var confirmation = PendingConfirmation()
    @State private var isChanging = false
    @State private var message: String?
    @State private var isPastTitle = false

    /// What the list knew about the title. It is nil while an arrival is being matched.
    let title: MediaTitle?
    let media: MediaStore
    private let knownName: String
    private let knownStatus: RequestStatus?
    private let arrival: LibraryArrival?

    init(
        title: MediaTitle?, name: String? = nil, media: MediaStore, status: RequestStatus? = nil,
        arrival: LibraryArrival? = nil
    ) {
        self.title = title
        self.media = media
        knownName = name ?? title?.title ?? ""
        knownStatus = status
        self.arrival = arrival
    }

    private var name: String { page?.title ?? title?.title ?? knownName }
    private var isLoading: Bool { title != nil && page == nil && !hasLoaded }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                TitleHero(name: name, summary: page?.summary, isLoading: isLoading,
                          picture: page?.backdrop ?? page?.poster ?? title?.poster,
                          arrival: title == nil ? arrival : nil)
                VStack(alignment: .leading, spacing: Metrics.sectionSpacing) { content }
                    .screenMargins()
            }
        }
        .scrollIndicators(.hidden)
        .ignoresSafeArea(.container, edges: .top)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > TitleHero.height - 80 } action: { _, isPast in
            isPastTitle = isPast
        }
        .screenBackground()
        .navigationTitle(isPastTitle ? name : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(isPastTitle ? .visible : .hidden, for: .navigationBar)
        .toolbar { toolbar }
        .sheetCloseButton(isDisabled: isChanging)
        .interactiveDismissDisabled(isChanging)
        .confirms($confirmation) { action in Task { await perform(action) } }
        .sheet(item: $form) { form in
            OrderSheet(form: form, media: media) { notice in await finish(notice) }
        }
        // Runs again on the way back from a page that finds copies.
        .task(id: title?.path) { await load() }
    }

    @ViewBuilder private var content: some View {
        if let status = page?.status ?? (page == nil ? knownStatus : nil) { RequestStatusLine(status: status) }
        if isLoading && arrival == nil {
            SkeletonBlock(cornerRadius: Metrics.controlHeight / 2)
                .frame(height: Metrics.controlHeight)
                .skeleton("Loading more about this title")
        } else {
            buttons
        }
        if let message { Text(message).font(Typeface.caption).foregroundStyle(palette.negative) }
        overview
        if let notice = page?.notice { note(notice) }
        if let page { rows(page) }
        if let cast = page?.cast, !cast.isEmpty { CastStrip(cast: cast) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !media.isDemo, let manage = page?.manage {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let edit = manage.edit {
                        Button(edit.title, systemImage: "pencil") { form = edit }
                    }
                    ForEach(manage.actions) { action in
                        Button(action.label, systemImage: "trash", role: action.isDestructive ? .destructive : nil) {
                            confirmation.first = action
                        }
                    }
                } label: {
                    if isChanging { ProgressView() } else { Label(manage.heading, systemImage: "ellipsis") }
                }
                .disabled(isChanging)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Typeface.caption).foregroundStyle(palette.textSecondary)
    }
}

// MARK: Sections

extension MediaDetailView {
    /// Playing the title comes first. Until that is possible, requesting it does.
    @ViewBuilder private var buttons: some View {
        let library = arrival?.detail.link ?? page?.library
        let request = page?.request
        if library != nil || request != nil || page?.trailer != nil {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                HStack(spacing: Metrics.rowSpacing) {
                    if let library {
                        link(library).buttonStyle(.homelabProminent)
                    } else if let request {
                        requestButton(request, label: request.button).buttonStyle(.homelabProminent)
                    }
                    if let trailer = page?.trailer { link(trailer).buttonStyle(.homelabCompact) }
                }
                if library != nil, let request {
                    requestButton(request, label: request.title).buttonStyle(.homelabCompact)
                }
            }
        }
    }

    private func link(_ link: ScreenLink) -> some View {
        Link(destination: link.url) { Label(link.label, systemImage: link.symbol) }
    }

    private func requestButton(_ request: OrderForm, label: String) -> some View {
        Button {
            if request.hasChoices { form = request } else { Task { await submit(request) } }
        } label: {
            if isChanging { ProgressView() } else { Text(media.isDemo ? "Requests unavailable in demo" : label) }
        }
        .disabled(media.isDemo || isChanging)
    }

    @ViewBuilder private var overview: some View {
        let caption = arrival?.detail.caption
        let text = arrival?.detail.overview ?? page?.overview ?? title?.overview ?? ""
        if caption != nil || !text.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if let caption {
                    Text(caption).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                }
                if !text.isEmpty { ExpandableText(text: text) }
            }
        }
    }

    /// Where copies and the quality are, or which seasons were requested for people who can't look for copies.
    @ViewBuilder
    private func rows(_ page: TitlePage) -> some View {
        if let copiesFailure {
            RequestFailure(message: copiesFailure) { await loadCopies() }
        } else if page.search != nil, copies == nil {
            RowCard { ValueRow(title: "Find a copy", value: "Not known yet") }
                .skeleton("Checking for copies")
        }
        if let notice = copies?.notice, copies?.target == nil { note(notice) }
        if let copies, !copies.seasons.isEmpty { seasons(copies, path: page.search ?? "") }
        if page.search == nil, let seasons = page.seasons, !seasons.rows.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader(seasons.heading)
                RowCard {
                    ForEach(seasons.rows) { season in
                        ValueRow(title: season.title, value: season.detail, accessory: nil)
                    }
                }
            }
        }
        let film = copies?.seasons.isEmpty == true && copies?.target != nil ? copies : nil
        if film != nil || page.quality != nil {
            RowCard {
                if let film { copiesRow(film, path: page.search ?? "") }
                if let quality = page.quality { ValueRow(title: "Quality", value: quality, accessory: nil) }
            }
        }
    }

    private func seasons(_ copies: CopiesPage, path: String) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(copies.seasonsHeading)
            RowCard {
                if copies.target != nil { copiesRow(copies, path: path) }
                ForEach(copies.seasons) { season in
                    NavigationLink { SeasonCopiesView(season: season, media: media) } label: {
                        ValueRow(title: season.title, value: season.state.label, valueSymbol: season.state.symbol,
                                 valueTone: season.state.tone ?? "")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func copiesRow(_ copies: CopiesPage, path: String) -> some View {
        NavigationLink { CopiesView(path: path, page: copies, media: media) } label: {
            ValueRow(title: copies.label, value: copies.target?.title)
        }
        .buttonStyle(.plain)
    }
}

// MARK: Loading and changes

extension MediaDetailView {
    private func load() async {
        guard let path = title?.path else { return }
        defer { if !Task.isCancelled { hasLoaded = true } }
        do {
            guard let latest = try await media.titlePage(path) else { return }
            page = latest
            message = nil
        } catch {
            message = media.message(for: error)
        }
        await loadCopies()
    }

    private func loadCopies() async {
        guard let path = page?.search else { return }
        copiesFailure = nil
        do { copies = try await media.copiesPage(path) ?? copies }
        catch { copiesFailure = media.message(for: error) }
    }

    private func submit(_ request: OrderForm) async {
        guard !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        do {
            let notice = try await media.submit(Order(form: request), to: request)
            await finish(notice)
        } catch {
            message = media.message(for: error)
        }
    }

    /// Shows the request's new state, and what the server had to add.
    private func finish(_ notice: String?) async {
        await load()
        if let notice { message = notice }
    }

    private func perform(_ action: ScreenAction) async {
        guard !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        do {
            try await media.perform(action)
            dismiss()
        } catch {
            message = media.message(for: error)
        }
    }
}

// MARK: Parts

/// A picture across the top that fades into the page, with the title over its lower edge.
private struct TitleHero: View {
    nonisolated static let height: CGFloat = 300

    @Environment(\.palette) private var palette
    let name: String
    let summary: String?
    let isLoading: Bool
    let picture: String?
    /// Lends its own picture until the title is known.
    let arrival: LibraryArrival?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(palette.surfaceRaised)
                .frame(height: Self.height)
                .overlay { image }
                .overlay { fade }
                .clipped()
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(name)
                    .font(Typeface.screenTitle)
                    .foregroundStyle(palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                if let summary {
                    Text(summary).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                } else if isLoading {
                    Text("Year · length · rating")
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                        .skeleton("")
                        .accessibilityHidden(true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, -Metrics.screenBottom)
        }
    }

    @ViewBuilder private var image: some View {
        if let arrival {
            ArrivalImage(arrival: arrival) { Color.clear }
        } else {
            MediaImage(path: picture, size: "w780") { Color.clear }
        }
    }

    /// Darkens the top a little too, so that the buttons stay legible.
    private var fade: some View {
        LinearGradient(stops: [
            .init(color: palette.canvas.opacity(0.4), location: 0),
            .init(color: palette.canvas.opacity(0), location: 0.35),
            .init(color: palette.canvas.opacity(0), location: 0.5),
            .init(color: palette.canvas, location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
}

private struct CastStrip: View {
    @Environment(\.palette) private var palette
    let cast: [TitlePage.CastMember]

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("Cast")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(cast.enumerated()), id: \.offset) { _, member in
                        VStack(spacing: 8) {
                            Circle()
                                .fill(palette.surfaceRaised)
                                .frame(width: 72, height: 72)
                                .overlay {
                                    MediaImage(path: member.photo, size: "w185") {
                                        Image(systemName: "person").foregroundStyle(palette.textTertiary)
                                    }
                                }
                                .clipShape(Circle())
                                .accessibilityHidden(true)
                            Text(member.name)
                                .font(Typeface.footnote)
                                .foregroundStyle(palette.textSecondary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        }
                        .frame(width: 88)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .fullWidthStrip()
        }
    }
}

/// How a request is getting on, with a bar while it downloads.
struct RequestStatusLine: View {
    @Environment(\.palette) private var palette
    let status: RequestStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    label
                    Spacer(minLength: 0)
                    detail
                }
                VStack(alignment: .leading, spacing: 4) {
                    label
                    detail
                }
            }
            if let progress = status.progress {
                ProgressView(value: progress)
                    .tint(palette.color(forTone: status.tone))
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var label: some View {
        Label(status.label, systemImage: status.symbol)
            .font(Typeface.headline)
            .foregroundStyle(palette.color(forTone: status.tone))
    }

    @ViewBuilder private var detail: some View {
        if let detail = status.detail, !detail.isEmpty {
            Text(detail)
                .font(Typeface.caption.monospacedDigit())
                .foregroundStyle(palette.textSecondary)
        }
    }
}
