import HomelabCore
import SwiftUI

struct MediaDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var page: TitlePage?
    @State private var order: Order?
    @State private var isRequesting = false
    @State private var isManaging = false
    @State private var hasLoaded = false
    @State private var message: String?

    /// What the list knew about the title. It is nil while an arrival is being matched.
    let title: MediaTitle?
    let name: String
    let media: MediaStore
    var status: RequestStatus?
    var arrival: LibraryArrival?

    init(
        title: MediaTitle?, name: String? = nil, media: MediaStore, status: RequestStatus? = nil,
        arrival: LibraryArrival? = nil
    ) {
        self.title = title
        self.name = name ?? title?.title ?? ""
        self.media = media
        self.status = status
        self.arrival = arrival
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                hero
                if let trailer = page?.trailer {
                    Link(destination: trailer.url) {
                        Label(trailer.label, systemImage: trailer.symbol)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
                if let arrival { arrivalInformation(arrival) }
                if let status = page?.status ?? status { RequestStatusRow(status: status) }
                if let page { details(page) } else { overview(title?.overview) }
                if isLoading {
                    VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                        SectionHeader("Quality")
                        SkeletonBlock(cornerRadius: Metrics.controlHeight / 2).frame(height: Metrics.controlHeight)
                    }
                    .skeleton("Loading more about this title")
                }
                if let message { Text(message).font(Typeface.caption).foregroundStyle(palette.negative) }
                if let path = page?.search { CopiesSection(path: path, media: media) }
                if let cast = page?.cast, !cast.isEmpty { castSection(cast) }
                if !media.isDemo, let manage = page?.manage {
                    MediaManagementSection(manage: manage, media: media, busy: $isManaging,
                                           reload: { await load() }, onRemoved: { dismiss() })
                }
            }
            .screenMargins()
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .navigationTitle(page?.title ?? title?.title ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isManaging)
        .screenBackground()
        .task(id: title?.path) { await load() }
        .sheetCloseButton(isDisabled: isManaging)
    }

    private var isLoading: Bool { title != nil && page == nil && !hasLoaded }

    private func load() async {
        guard let path = title?.path else { return }
        defer { if !Task.isCancelled { hasLoaded = true } }
        do {
            guard let latest = try await media.titlePage(path) else { return }
            page = latest
            order = latest.request.map(Order.init(form:))
            message = nil
        } catch {
            message = media.message(for: error)
        }
    }

    @ViewBuilder
    private func details(_ page: TitlePage) -> some View {
        if let seasons = page.seasons { requestedSeasons(seasons) }
        if let quality = page.quality {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader("Quality")
                Text(quality).font(Typeface.body).foregroundStyle(palette.textSecondary)
            }
        }
        overview(page.overview)
        if let notice = page.notice {
            Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
        }
        if let form = page.request, let order = Binding($order) {
            OrderFields(form: form, order: order)
            requestButton(form, order: order.wrappedValue)
        }
    }

    @ViewBuilder
    private func overview(_ text: String?) -> some View {
        if let text, !text.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader("Overview")
                Text(text).font(Typeface.body).foregroundStyle(palette.textSecondary)
            }
        }
    }

    private func arrivalInformation(_ arrival: LibraryArrival) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(arrival.detail.heading)
            ForEach(arrival.detail.lines, id: \.self) { line in
                Text(line).font(Typeface.body).foregroundStyle(palette.textSecondary)
            }
            Link(destination: arrival.detail.link.url) {
                Label(arrival.detail.link.label, systemImage: arrival.detail.link.symbol)
            }
            .buttonStyle(.homelabProminent)
        }
    }

    private func requestedSeasons(_ seasons: TitlePage.Seasons) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(seasons.heading)
            ForEach(seasons.rows) { season in
                HStack {
                    Text(season.title)
                    Spacer()
                    if let detail = season.detail {
                        Text(detail).foregroundStyle(palette.textSecondary)
                    }
                }
                .font(Typeface.body)
                .foregroundStyle(palette.textPrimary)
                .padding(.vertical, 4)
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let backdrop = page?.backdrop {
                MediaArtwork(path: backdrop, aspectRatio: 16.0 / 9, size: "w780")
                titleBlock
            } else if let arrival, title == nil {
                HStack(alignment: .center, spacing: 16) {
                    LibraryPoster(arrival: arrival).frame(width: 96)
                    titleBlock
                }
            } else if let poster = page?.poster ?? title?.poster {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 16) {
                        MediaPoster(path: poster, width: 96, height: 144)
                        titleBlock
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        MediaPoster(path: poster, width: 96, height: 144)
                        titleBlock
                    }
                }
            } else {
                titleBlock
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(page?.title ?? title?.title ?? name)
                .font(Typeface.screenTitle)
                .foregroundStyle(palette.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if let page {
                Text(page.summary)
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textSecondary)
                if !page.genres.isEmpty {
                    Text(page.genres)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            } else if isLoading {
                Text("Year · length · rating")
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textSecondary)
                    .skeleton("")
                    .accessibilityHidden(true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func castSection(_ cast: [TitlePage.CastMember]) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("Cast")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(cast.enumerated()), id: \.offset) { _, member in
                        VStack(alignment: .leading, spacing: 8) {
                            MediaArtwork(path: member.photo, aspectRatio: 1, size: "w185", placeholderSymbol: "person")
                                .frame(width: 64, height: 64)
                            Text(member.name)
                                .font(Typeface.caption.weight(.semibold))
                                .foregroundStyle(palette.textPrimary)
                            if let character = member.character, !character.isEmpty {
                                Text(character)
                                    .font(Typeface.footnote)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        .frame(width: 112, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .fullWidthStrip()
        }
    }

    private func requestButton(_ form: OrderForm, order: Order) -> some View {
        Button {
            Task {
                isRequesting = true
                defer { isRequesting = false }
                do {
                    message = try await media.submit(order, to: form)
                    if message == nil { dismiss() }
                } catch {
                    message = media.message(for: error)
                }
            }
        } label: {
            if isRequesting { ProgressView() }
            else { Text(media.isDemo ? "Requests unavailable in demo" : form.button) }
        }
        .buttonStyle(.homelabProminent)
        .disabled(media.isDemo || isRequesting || !order.isComplete)
    }
}

/// The choices in a request form, with whatever the server offers.
private struct OrderFields: View {
    @Environment(\.palette) private var palette
    let form: OrderForm
    @Binding var order: Order

    var body: some View {
        if let seasons = form.seasons, !seasons.options.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader(seasons.heading)
                if let all = seasons.all {
                    Toggle(all, isOn: $order.everySeason)
                        .tint(palette.accent)
                        .frame(minHeight: 44)
                }
                if !order.everySeason {
                    ForEach(seasons.options) { season in
                        Toggle(season.title, isOn: Binding(
                            get: { order.seasons.contains(season.number) },
                            set: { chosen in
                                if chosen { order.seasons.insert(season.number) }
                                else { order.seasons.remove(season.number) }
                            }
                        ))
                        .tint(palette.accent)
                        .frame(minHeight: 44)
                    }
                }
            }
        }
        if !form.quality.options.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader(form.quality.heading)
                Picker(form.quality.heading, selection: $order.quality) {
                    ForEach(Array(form.quality.options.enumerated()), id: \.offset) { _, option in
                        Text(option.label).tag(option.value)
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }
}

private struct MediaManagementSection: View {
    @Environment(\.palette) private var palette
    let manage: TitlePage.Management
    let media: MediaStore
    @Binding var busy: Bool
    let reload: () async -> Void
    let onRemoved: () -> Void

    @State private var confirmation = PendingConfirmation()
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(manage.heading)
            if let form = manage.edit {
                NavigationLink("Edit request") { MediaEditView(form: form, media: media, onSave: reload) }
                    .frame(minHeight: 44)
            }
            ForEach(manage.actions) { action in
                Button(action.label, role: action.isDestructive ? .destructive : nil) { confirmation.first = action }
                    .tint(action.isDestructive ? palette.negative : palette.accent)
                    .frame(minHeight: 44)
            }
            if let message {
                Text(message).font(Typeface.caption).foregroundStyle(palette.negative)
                Button("Reload management") { Task { await reload() } }
            }
            if busy { ProgressView().accessibilityLabel("Loading title management") }
        }
        .buttonStyle(.bordered)
        .disabled(busy)
        .confirms($confirmation) { action in Task { await perform(action) } }
    }

    private func perform(_ action: ScreenAction) async {
        guard !busy else { return }
        busy = true
        message = nil
        do {
            try await media.perform(action)
            onRemoved()
        } catch {
            message = media.message(for: error)
        }
        busy = false
    }
}

private struct MediaEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    let form: OrderForm
    let media: MediaStore
    let onSave: () async -> Void

    @State private var order: Order
    @State private var busy = false
    @State private var message: String?

    init(form: OrderForm, media: MediaStore, onSave: @escaping () async -> Void) {
        self.form = form
        self.media = media
        self.onSave = onSave
        _order = State(initialValue: Order(form: form))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                OrderFields(form: form, order: $order)
                if let message {
                    Text(message).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                }
                Button { Task { await save() } } label: {
                    if busy { ProgressView() } else { Text(form.button) }
                }
                .buttonStyle(.homelabProminent)
                .disabled(!order.isComplete)
            }
            .screenMargins()
        }
        .disabled(busy)
        .screenBackground()
        .navigationTitle(form.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(busy)
        .interactiveDismissDisabled(busy)
    }

    private func save() async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            message = try await media.submit(order, to: form)
            if message == nil {
                await onSave()
                dismiss()
            }
        } catch {
            message = media.message(for: error)
        }
    }
}
