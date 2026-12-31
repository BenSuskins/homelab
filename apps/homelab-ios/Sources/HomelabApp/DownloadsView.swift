import HomelabCore
import SwiftUI

/// Draws the Downloads screen as the server describes it. The server decides what
/// is offered, how it is worded and what needs confirming.
struct DownloadsView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @State private var downloads: DownloadsStore

    init(screens: ScreenClient) { _downloads = State(initialValue: DownloadsStore(screens: screens)) }

    var body: some View {
        DownloadsScreen(title: "Downloads", downloads: downloads) {
            if let page = downloads.page {
                if let stuck = page.stuck { stuckRows(stuck) }
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    if page.active.items.isEmpty {
                        EmptyState(title: page.empty.title, message: page.empty.message, symbol: page.empty.symbol)
                    } else {
                        SectionHeader(page.active.heading)
                        DownloadRows(items: page.active.items, downloads: downloads)
                    }
                }
                if page.finished != nil || page.speeds != nil { links(page) }
                if let notice = page.notice {
                    Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                }
            } else if downloads.isUnavailable {
                EmptyState(title: "Downloads unavailable", message: "This server does not offer downloads.")
            } else if downloads.message == nil {
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    SectionHeader("Downloading")
                    SkeletonRows(count: 3, hasIcon: false)
                }
                .skeleton("Loading downloads")
            }
        }
        .toolbar {
            if let actions = downloads.page?.actions, !actions.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Actions for every download", systemImage: "ellipsis") {
                        ForEach(actions) { action in
                            Button(action.label, systemImage: action.symbol ?? "circle") { downloads.tap(action) }
                                .disabled(action.isDisabled)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func stuckRows(_ stuck: DownloadsPage.Stuck) -> some View {
        if let notice = stuck.notice {
            Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
        }
        if !stuck.rows.isEmpty {
            RowCard(dividerInset: Metrics.textInset(after: Metrics.iconBadge)) {
                ForEach(stuck.rows) { row in
                    NavigationLink { StuckDownloadView(row: row, media: media) } label: { stuckLabel(row) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    private func stuckLabel(_ row: CopyRow) -> some View {
        HStack(spacing: Metrics.rowSpacing) {
            DashboardIcon(symbol: "exclamationmark.triangle.fill", tint: palette.warning)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                if let detail = row.detail {
                    Text(detail).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            RowAccessory()
        }
        .cardRow()
        .accessibilityElement(children: .combine)
    }

    private func links(_ page: DownloadsPage) -> some View {
        RowCard {
            if let finished = page.finished {
                NavigationLink { FinishedDownloadsView(downloads: downloads) } label: {
                    ValueRow(title: finished.heading, value: finished.count)
                }
                .buttonStyle(.plain)
            }
            if let speeds = page.speeds {
                NavigationLink { SpeedLimitsView(downloads: downloads) } label: {
                    ValueRow(title: speeds.title, value: speeds.detail)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct FinishedDownloadsView: View {
    let downloads: DownloadsStore

    var body: some View {
        DownloadsScreen(title: downloads.page?.finished?.heading ?? "Finished", downloads: downloads) {
            if let items = downloads.page?.finished?.items {
                DownloadRows(items: items, downloads: downloads)
            } else {
                EmptyState(title: "Nothing finished", message: "Downloads appear here when they are done.")
            }
        }
    }
}

private struct SpeedLimitsView: View {
    @Environment(\.palette) private var palette
    let downloads: DownloadsStore

    var body: some View {
        DownloadsScreen(title: downloads.page?.speeds?.title ?? "Speed limits", downloads: downloads) {
            if let speeds = downloads.page?.speeds {
                RowCard {
                    Toggle(isOn: Binding(get: { speeds.mode.on }, set: { _ in downloads.change(speeds.mode.path) })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(speeds.mode.label, systemImage: speeds.mode.symbol)
                                .font(Typeface.body)
                                .foregroundStyle(palette.textPrimary)
                            Text(speeds.mode.detail).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                        }
                    }
                    .tint(palette.accent)
                    .cardRow()
                    ForEach(speeds.limits) { field in
                        Button { downloads.editing = field } label: { ValueRow(title: field.label, value: field.value) }
                            .buttonStyle(.plain)
                    }
                }
            } else if let notice = downloads.page?.notice {
                Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
            }
        }
        .sheet(item: Bindable(downloads).editing) { field in
            NumberFieldEditor(field: field) { downloads.change(field.path, value: $0) }
        }
    }
}

// MARK: Rows

private struct DownloadRows: View {
    let items: [DownloadsPage.Item]
    let downloads: DownloadsStore

    var body: some View {
        RowCard {
            ForEach(items) { DownloadRow(item: $0, downloads: downloads) }
        }
    }
}

/// One download. Tapping it shows the exact figures and the release's own name.
private struct DownloadRow: View {
    @Environment(\.palette) private var palette
    @State private var isExpanded = false
    let item: DownloadsPage.Item
    let downloads: DownloadsStore

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.rowSpacing) {
            Button { withAnimation(.snappy) { isExpanded.toggle() } } label: { text }
                .buttonStyle(.plain)
                .accessibilityHint(isExpanded ? "Hides the details" : "Shows the details")
            MoreMenu(label: "Actions for \(item.title)") {
                ForEach(item.actions) { action in
                    Button(action.label, role: action.isDestructive ? .destructive : nil) { downloads.tap(action) }
                        .disabled(action.isDisabled)
                }
            }
        }
        .cardRow()
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title)
                .font(Typeface.headline)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(isExpanded ? nil : 2)
            if item.progress < 1 {
                ProgressView(value: item.progress)
                    .tint(palette.color(forTone: item.tone))
                    .accessibilityHidden(true)
            }
            Text(item.detail)
                .font(Typeface.caption.monospacedDigit())
                .foregroundStyle(item.tone == "warning" ? palette.warning : palette.textSecondary)
            if isExpanded {
                ForEach(item.more, id: \.self) { line in
                    Text(line).font(Typeface.footnote).foregroundStyle(palette.textTertiary)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: Loading and changes

/// What Downloads and the pages it opens share.
@Observable @MainActor
private final class DownloadsStore {
    private(set) var page: DownloadsPage?
    private(set) var message: String?
    private(set) var isUnavailable = false
    private(set) var isChanging = false
    var confirmation = PendingConfirmation()
    var editing: ScreenNumberField?

    private let screens: ScreenClient
    /// Goes up with every change, so that a reading from before it is dropped.
    private var changes = 0

    init(screens: ScreenClient) { self.screens = screens }

    /// Keeps the reading current until the screen goes away.
    func follow() async {
        if page == nil {
            isUnavailable = await Backend.current()?.manifest.placement("media.downloads") == nil
        }
        while !Task.isCancelled {
            if editing == nil && !confirmation.isActive { await refresh() }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
        }
    }

    func refresh() async {
        guard !isUnavailable, !isChanging else { return }
        await read(problem: nil)
    }

    func tap(_ action: ScreenAction) {
        if action.confirm == nil { perform(action) } else { confirmation.first = action }
    }

    func perform(_ action: ScreenAction) {
        if let path = action.path { change(path) }
    }

    func change(_ path: String, value: Int? = nil) {
        guard !isUnavailable, !isChanging else { return }
        isChanging = true
        changes += 1
        Task {
            defer { isChanging = false }
            var problem: String?
            do {
                try await screens.post(path, value: value)
            } catch {
                problem = (error as? ScreenFailure)?.message
                    ?? "Could not verify the action. Check the queue before retrying."
            }
            await read(problem: problem)
        }
    }

    private func read(problem: String?) async {
        let current = changes
        var problem = problem
        do {
            let latest: DownloadsPage = try await screens.load(DownloadsPage.path)
            guard current == changes else { return }
            page = latest
        } catch {
            problem = problem ?? (error as? ScreenFailure)?.message ?? "Refresh failed. Showing last reading."
        }
        if current == changes, !Task.isCancelled { message = problem }
    }
}

private struct DownloadsScreen<Content: View>: View {
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var phase
    let title: String
    let downloads: DownloadsStore
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let message = downloads.message {
                    Text(message).font(Typeface.caption).foregroundStyle(palette.warning)
                }
                content()
            }
            .disabled(downloads.isChanging)
            .screenMargins()
        }
        .scrollIndicators(.hidden)
        .pushedScreen(title)
        .refreshable { await downloads.refresh() }
        .confirms(Bindable(downloads).confirmation) { downloads.perform($0) }
        .task(id: phase) {
            guard phase == .active else { return }
            await downloads.follow()
        }
    }
}

private struct NumberFieldEditor: View {
    @Environment(\.dismiss) private var dismiss
    let field: ScreenNumberField
    let save: (Int) -> Void
    @State private var input = ""

    private var value: Int? {
        guard let number = Int(input), (0...field.maximum).contains(number) else { return nil }
        return number
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                Text(field.heading).font(Typeface.headline)
                Text(field.detail).font(Typeface.caption)
                HStack {
                    TextField(field.prompt, text: $input)
                        .keyboardType(.numberPad)
                        .controlField()
                    Text(field.unit)
                }
                Text(field.note).font(Typeface.caption)
                if !input.isEmpty && value == nil {
                    Text(field.invalid).font(Typeface.caption)
                }
                Spacer()
            }
            .padding(Metrics.gutter)
            .screenBackground()
            .navigationTitle(field.title)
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
        .presentationDragIndicator(.visible)
    }
}
