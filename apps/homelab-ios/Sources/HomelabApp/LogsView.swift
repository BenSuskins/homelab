import HomelabCore
import SwiftUI

/// Container logs. The server reads the lines apart, filters and counts them.
/// This screen draws what comes back and holds the list still while someone reads older lines.
struct LogsView: View {
    var hostFilter: String? = nil
    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette

    @State private var isShowingProfile = false
    @State private var inspected: LogPage.Row?
    @State private var heldRows: [LogPage.Row]?
    @State private var searchText = ""

    private var logs: LogScreens { session.logScreens }
    private var rows: [LogPage.Row] { logs.page?.list.rows ?? [] }
    private var pendingCount: Int {
        guard let heldRows else { return 0 }
        return rows.prefix { $0.id != heldRows.first?.id }.count
    }

    var body: some View {
        ScrollViewReader { position in
            ScrollView { logContent }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top > 180
                } action: { _, readsOlderLines in
                    if readsOlderLines && heldRows == nil { heldRows = rows }
                    if !readsOlderLines { heldRows = nil }
                }
                .safeAreaInset(edge: .top) {
                    if pendingCount > 0 {
                        Button("\(pendingCount) new lines · Show latest") {
                            heldRows = nil
                            position.scrollTo("logs-top", anchor: .top)
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                    }
                }
                .refreshable { await logs.refresh() }
                .task {
                    searchText = logs.search
                    await logs.open(host: hostFilter)
                }
                .task(id: searchText) {
                    // Wait for a pause in the typing.
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, searchText != logs.search else { return }
                    heldRows = nil
                    await logs.find(searchText)
                }
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .pushedScreen("Logs", profileAction: { isShowingProfile = true })
        .onDisappear { logs.pause() }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
        .sheet(item: $inspected) { row in
            LogDetailView(row: row) { isolate in
                inspected = nil
                change { await logs.choose(isolate.value, for: isolate.name) }
            }
        }
    }

    private var logContent: some View {
        LazyVStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            Color.clear.frame(height: 0).id("logs-top")
            if let page = logs.page {
                liveStatus(page)
                searchField(page.search)
                filters(page)
            }
            if let failure = logs.failure {
                RequestFailure(message: screenMessage(failure)) { await logs.resume() }
                if logs.page != nil { OffTailnetNotice(detail: "Showing the last successful read") }
            }
            if let page = logs.page {
                levels(page.list.levels)
                summary(page)
                entries(page.list)
            } else if logs.failure == nil || logs.isRefreshing {
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    Card { SkeletonLabel() }
                    SkeletonBlock(cornerRadius: Metrics.controlHeight / 2).frame(height: Metrics.controlHeight)
                    SkeletonRows(count: 8, hasIcon: false)
                }
                .skeleton("Loading logs")
            }
        }
        .screenMargins()
    }

    private func liveStatus(_ page: LogPage) -> some View {
        Card {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    streamLabel(page)
                    Spacer(minLength: 0)
                    liveToggle
                }
                VStack(alignment: .leading, spacing: 8) {
                    streamLabel(page)
                    liveToggle
                }
            }
        }
    }

    private func streamLabel(_ page: LogPage) -> some View {
        HStack(spacing: 12) {
            DashboardIcon(symbol: "doc.text", tint: logs.isLive ? palette.positive : palette.textSecondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(logs.isLive ? "Live log stream" : "Log stream paused")
                    .font(Typeface.headline)
                    .foregroundStyle(palette.textPrimary)
                Text(page.detail)
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textSecondary)
            }
        }
    }

    private func searchField(_ prompt: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.textTertiary)
            TextField(prompt, text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
        }
        .font(Typeface.body)
        .controlField()
    }

    // MARK: Controls

    private func filters(_ page: LogPage) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(page.filters) { filter in
                    FilterMenu(filter: filter, selection: logs.selection(of: filter)) { option in
                        change { await logs.choose(option.value, for: filter.name) }
                    }
                }
            }
            if let selected = logs.selection(of: page.range) {
                ScrollView(.horizontal) {
                    RangePicker(
                        values: page.range.options, selection: selected,
                        label: \.label, accessibilityLabel: \.spokenLabel
                    ) { option in
                        change { await logs.choose(option.value, for: page.range.name) }
                    }
                }
                .fullWidthStrip()
            }
        }
    }

    /// Counts and not bare names, because they answer "is there anything red" before a tap.
    private func levels(_ levels: [LogPage.Level]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(levels) { level in
                    LevelChip(level: level, isSelected: logs.isSelected(level)) {
                        change { await logs.toggle(level) }
                    }
                }
            }
        }
        .fullWidthStrip()
    }

    private var liveToggle: some View {
        Button {
            if logs.isLive { logs.pause() } else { change { await logs.resume() } }
        } label: {
            Label(logs.isLive ? "Pause" : "Resume", systemImage: logs.isLive ? "pause.fill" : "play.fill")
        }
        .buttonStyle(.homelabCompact)
        .accessibilityLabel(logs.isLive ? "Pause live logs" : "Start live logs")
    }

    private func summary(_ page: LogPage) -> some View {
        SectionHeader(page.heading) {
            if logs.isRefreshing {
                ProgressView().controlSize(.mini).tint(palette.textTertiary)
            } else {
                Text(page.list.summary)
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textTertiary)
            }
        }
    }

    // MARK: Lines

    @ViewBuilder
    private func entries(_ list: LogPage.List) -> some View {
        let visible = heldRows ?? list.rows

        if visible.isEmpty {
            if let empty = list.empty {
                EmptyState(title: empty.title, message: empty.message, symbol: empty.symbol)
            }
            if let clear = list.clear {
                Button(clear) {
                    change { await logs.clearFilters() }
                    searchText = ""
                }
                .font(Typeface.caption)
                .foregroundStyle(palette.accent)
                .frame(maxWidth: .infinity, minHeight: Metrics.touchTarget)
            }
        } else {
            Card(padding: 0) {
                // Lazy, because the selected window can contain hundreds of lines.
                LazyVStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { item in
                        if item.offset > 0 {
                            RowDivider()
                        }
                        Button { inspected = item.element } label: {
                            LogRow(row: item.element)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// Another choice means another list, so let go of the one being read.
    private func change(_ choice: @escaping @MainActor () async -> Void) {
        heldRows = nil
        Task { await choice() }
    }
}

// MARK: Row

/// A compact preview of a line. The detail sheet holds the rest.
private struct LogRow: View {
    let row: LogPage.Row

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.rowSpacing) {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        level
                        source
                        Spacer(minLength: 0)
                        age
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            level
                            age
                        }
                        source
                    }
                }
                Text(row.message)
                    .font(row.code ? Typeface.caption.monospaced() : Typeface.caption)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            RowAccessory()
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, Metrics.rowPadding)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }

    private var level: some View {
        Pill(text: row.level.label, tint: palette.color(forTone: row.level.tone))
    }

    private var source: some View {
        Text(row.source)
            .font(Typeface.footnote.weight(.medium))
            .foregroundStyle(palette.textSecondary)
    }

    private var age: some View {
        Text(RelativeTime.ago(row.writtenAt))
            .font(Typeface.footnote)
            .foregroundStyle(palette.textTertiary)
    }
}

/// One level and how many lines of it there are.
private struct LevelChip: View {
    let level: LogPage.Level
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        let tint = palette.color(forTone: level.tone)
        let isDisabled = level.disabled && !isSelected

        Button(action: action) {
            HStack(spacing: 4) {
                Text(level.label)
                    .font(Typeface.footnote)
                Text("\(level.count)")
                    .font(Typeface.footnote.monospacedDigit())
                    .foregroundStyle(isSelected ? tint.opacity(0.8) : palette.textTertiary)
            }
            .foregroundStyle(isSelected ? tint : palette.textSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(
                Capsule().fill(isSelected ? tint.opacity(0.14) : palette.surfaceRaised)
            )
            .overlay(
                Capsule().strokeBorder(
                    isSelected ? tint.opacity(0.5) : Color.clear,
                    lineWidth: Metrics.hairline
                )
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A menu and not a wheel, because there can be twenty-five containers.
private struct FilterMenu: View {
    @Environment(\.palette) private var palette

    let filter: ScreenFilter
    let selection: ScreenFilter.Option?
    let onSelect: (ScreenFilter.Option) -> Void

    var body: some View {
        Menu {
            ForEach(filter.options) { option in
                Button(option.label) { onSelect(option) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(selection?.label ?? filter.label)
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(Typeface.footnote.weight(.semibold))
                    .foregroundStyle(palette.textTertiary)
            }
            .controlField()
        }
        .accessibilityLabel(filter.label)
        .accessibilityValue(selection?.label ?? "")
    }
}

/// Log timestamps, to the millisecond. Two lines a millisecond apart is the
/// difference between a cause and a coincidence, so the row shows it.
///
/// Statics, because a formatter is expensive to build.
enum LogTime {
    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMM yyyy 'at' HH:mm:ss.SSS"
        return formatter
    }()

    static func clock(_ date: Date) -> String { clockFormatter.string(from: date) }
    static func stamp(_ date: Date) -> String { stampFormatter.string(from: date) }
}

