import HomelabCore
import SwiftUI

/// Container logs from Loki, filtered by host and container rather than by a
/// free-text LogQL box — the label values come from Loki itself, so the pickers
/// can only produce a selector that matches something.
///
/// The filters were four rows of a settings-style form. They are now a row of
/// menus that reads like a query, which is what it is.
///
/// Rows show a line taken apart rather than a line printed: `LogRecord` reads
/// the level, the timestamp and the message out of whichever shape the
/// container writes, and the rest of the fields become chips. Tapping a row
/// opens everything that was parsed out of it, plus the raw line underneath.
struct LogsView: View {
    var embedded = false
    var hostFilter: String? = nil
    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    @State private var isShowingProfile = false
    @State private var inspected: LokiLogEntry?
    @State private var heldEntries: [LokiLogEntry]?

    private var displayedEntries: [LokiLogEntry] { heldEntries ?? monitor.visibleEntries }
    private var pendingCount: Int {
        guard let heldEntries else { return 0 }
        let identifiers = Set(heldEntries.map(\.id))
        return monitor.visibleEntries.filter { !identifiers.contains($0.id) }.count
    }

    private var monitor: LogMonitor { session.logMonitor }

    var body: some View {
        Group {
            if embedded {
                logContent
            } else {
                ScrollViewReader { position in
                    ScrollView { logContent }
                        .onScrollGeometryChange(for: Bool.self) { geometry in
                            geometry.contentOffset.y + geometry.contentInsets.top > 180
                        } action: { _, readsOlderLines in
                            if readsOlderLines && heldEntries == nil { heldEntries = monitor.visibleEntries }
                            if !readsOlderLines { heldEntries = nil }
                        }
                        .safeAreaInset(edge: .top) {
                            if pendingCount > 0 {
                                Button("\(pendingCount) new lines · Show latest") {
                                    heldEntries = nil
                                    position.scrollTo("logs-top", anchor: .top)
                                }
                                .buttonStyle(.bordered)
                                .frame(minHeight: 44)
                            }
                        }
                        .refreshable { await monitor.refresh() }
                        .task {
                            monitor.selectedHost = hostFilter
                            await monitor.refresh()
                            monitor.setTailing(true)
                        }
                }
            }
        }
        .onChange(of: monitor.search) { _, _ in heldEntries = nil }
        .onChange(of: monitor.selectedLevel) { _, _ in heldEntries = nil }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .toolbar(.hidden, for: .navigationBar)
        .screenBackground()
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(
                title: "Logs",
                backTitle: "Health",
                onBack: { dismiss() },
                profileAction: embedded ? nil : { isShowingProfile = true }
            )
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 2)
            .padding(.bottom, 8)
            .background(palette.canvas)
        }
        .onDisappear { monitor.stopTail() }
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .topBarTrailing) {
                    ProfileButton { isShowingProfile = true }
                }
            }
        }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
        .sheet(item: $inspected) { entry in
            LogDetailView(entry: entry) { container in
                inspected = nil
                monitor.selectedContainer = container
                reload()
            }
        }
    }

    private var logContent: some View {
        LazyVStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            Color.clear.frame(height: 0).id("logs-top")
            liveStatus
            searchField
            filters
            if let failure = monitor.failure {
                RequestFailure(message: failure.displayMessage) { await monitor.refresh() }
                if !monitor.snapshot.entries.isEmpty {
                    OffTailnetNotice(detail: "Showing the last successful read")
                }
            }
            levels
            summary
            if monitor.snapshot.lastRefreshedAt == nil {
                if monitor.isRefreshing { ProgressView("Loading logs…") }
                else if monitor.failure == nil { Text("Logs not loaded. Pull to refresh.") }
            } else {
                entries
            }
        }
        .padding(.horizontal, embedded ? 0 : Metrics.gutter)
        .padding(.bottom, embedded ? 0 : 28)
    }

    private var liveStatus: some View {
        Card(padding: 0) {
            HStack(spacing: 9) {
                StatusDot(colour: monitor.isTailing ? palette.positive : palette.textTertiary, size: 7, isPulsing: monitor.isTailing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(monitor.isTailing ? "Live log stream" : "Log stream paused")
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("\(monitor.snapshot.containers.count) containers · latest activity first")
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 50)
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.textTertiary)
            TextField(
                "Search message or container",
                text: Binding(get: { monitor.search }, set: { monitor.search = $0 })
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
        }
        .font(Typeface.caption)
        .padding(.horizontal, 13)
        .frame(minHeight: 46)
        .background(palette.surfaceRaised, in: RoundedRectangle(cornerRadius: Metrics.innerCorner, style: .continuous))
    }

    // MARK: Controls

    private var filters: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                FilterMenu(
                    label: "Host",
                    selection: monitor.selectedHost,
                    options: monitor.snapshot.hosts,
                    emptyTitle: "All hosts"
                ) { host in
                    monitor.selectedHost = host
                    reload()
                }

                FilterMenu(
                    label: "Container",
                    selection: monitor.selectedContainer,
                    options: monitor.snapshot.containers,
                    emptyTitle: "All containers"
                ) { container in
                    monitor.selectedContainer = container
                    reload()
                }
            }

            HStack(spacing: 8) {
                rangePicker

                Spacer(minLength: 4)

                tailToggle
            }
        }
    }

    private var rangePicker: some View {
        HStack(spacing: 5) {
            ForEach(LogRange.allCases) { range in
                let isSelected = LogRange.matching(monitor.range) == range

                Button {
                        monitor.range = range.seconds
                        reload()
                } label: {
                    Text(range.label)
                        .font(Typeface.caption.weight(.medium))
                        .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .background {
                            Capsule()
                                .fill(isSelected ? palette.surfaceRaised : .clear)
                        }
                        .overlay {
                            Capsule()
                                .strokeBorder(palette.border, lineWidth: Metrics.hairline)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(range.accessibilityLabel)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    /// The level filter. Counts rather than bare names, because the useful
    /// question on this screen is "is there anything red in the last hour" and
    /// the chips answer it before you tap one.
    ///
    /// Filtered on the device: Alloy ships container stdout verbatim, so there
    /// is no level label for Loki to select on.
    private var levels: some View {
        let counts = monitor.levelCounts

        return ScrollView(.horizontal) {
            HStack(spacing: 6) {
                LevelChip(
                    title: "All",
                    count: counts.values.reduce(0, +),
                    tint: palette.textSecondary,
                    isSelected: monitor.selectedLevel == nil
                ) {
                    monitor.selectedLevel = nil
                }

                ForEach(LogLevel.bySeverity, id: \.self) { level in
                    LevelChip(
                        title: level.label,
                        count: counts[level] ?? 0,
                        tint: palette.color(for: level),
                        isSelected: monitor.selectedLevel == level
                    ) {
                        monitor.selectedLevel = monitor.selectedLevel == level ? nil : level
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
    }

    private var tailToggle: some View {
        Button {
            monitor.setTailing(!monitor.isTailing)
        } label: {
            HStack(spacing: 5) {
                StatusDot(
                    colour: monitor.isTailing ? palette.positive : palette.textTertiary,
                    size: 6,
                    isPulsing: monitor.isTailing
                )
                Text(monitor.isTailing ? "Live" : "Paused")
                    .font(Typeface.footnote)
                    .foregroundStyle(
                        monitor.isTailing ? palette.textPrimary : palette.textSecondary
                    )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(monitor.isTailing ? palette.surface : palette.surfaceRaised)
            )
            .overlay(
                Capsule().strokeBorder(
                    monitor.isTailing ? palette.positive.opacity(0.4) : palette.border,
                    lineWidth: Metrics.hairline
                )
            )
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityLabel(monitor.isTailing ? "Pause live logs" : "Start live logs")
    }

    private var summary: some View {
        SectionHeader("Recent entries") {
            if monitor.isRefreshing {
                ProgressView().controlSize(.mini).tint(palette.textTertiary)
            } else {
                let shown = monitor.visibleEntries.count
                let total = monitor.snapshot.entries.count
                Text(shown == total ? "\(total) lines" : "\(shown) of \(total) lines")
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textTertiary)
            }
        }
    }

    // MARK: Lines

    @ViewBuilder
    private var entries: some View {
        let visible = displayedEntries

        if visible.isEmpty {
            EmptyState(
                title: monitor.snapshot.entries.isEmpty
                    ? "No logs in this window"
                    : "Nothing matches these filters",
                message: monitor.snapshot.entries.isEmpty
                    ? "Nothing matched the selected host, container and range."
                    : "\(monitor.snapshot.entries.count) lines were read — "
                        + "none of them match the level or the search.",
                symbol: "doc.text.magnifyingglass"
            )

            if monitor.hasFilters {
                Button("Clear filters") { monitor.clearFilters() }
                    .font(Typeface.caption)
                    .foregroundStyle(palette.accent)
                    .frame(maxWidth: .infinity)
            }
        } else {
            Card(padding: 0) {
                // Lazy, because the selected window can contain hundreds of lines.
                LazyVStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { item in
                        if item.offset > 0 {
                            Rectangle()
                                .fill(palette.border)
                                .frame(height: Metrics.hairline)
                        }
                        Button { inspected = item.element } label: {
                            LogRow(entry: item.element)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func reload() {
        heldEntries = nil
        let shouldResumeTail = monitor.isTailing
        monitor.stopTail()
        Task {
            await monitor.refresh()
            if shouldResumeTail { monitor.setTailing(true) }
        }
    }
}

// MARK: Row

/// A compact entry preview; the detail sheet holds the full structured record.
private struct LogRow: View {
    let entry: LokiLogEntry

    @Environment(\.palette) private var palette

    private var record: LogRecord { entry.record }
    private var tint: Color { palette.color(for: record.level) }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle()
                .fill(record.level.isNotable ? tint : Color.clear)
                .frame(width: 2)

            VStack(alignment: .leading, spacing: 3) {
                header
                message
            }
            .padding(.vertical, 9)
            .padding(.trailing, 12)

            Image(systemName: "chevron.right")
                .font(Typeface.footnote)
                .foregroundStyle(palette.textTertiary)
                .padding(.top, 9)
                .padding(.trailing, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background(record.level == .error ? palette.negative.opacity(0.05) : Color.clear)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(record.level.label.uppercased())
                .font(.system(.caption2, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(tint.opacity(0.12)))

            if let host = entry.host {
                Text(host)
                    .font(Typeface.footnote.weight(.medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
            }

            if let container = entry.container {
                Text(container)
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Text(RelativeTime.ago(entry.writtenAt))
                .font(Typeface.footnote)
                .foregroundStyle(palette.textTertiary)
        }
    }

    private var message: some View {
        Text(record.message)
            .font(.system(.caption2, design: record.isStructured ? .default : .monospaced))
            .foregroundStyle(palette.textPrimary)
            .lineLimit(1)
            .multilineTextAlignment(.leading)
    }
}

/// One level and how many lines of it there are.
private struct LevelChip: View {
    let title: String
    let count: Int
    let tint: Color
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(Typeface.footnote)
                Text("\(count)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(isSelected ? tint.opacity(0.8) : palette.textTertiary)
            }
            .foregroundStyle(isSelected ? tint : palette.textSecondary)
            .padding(.horizontal, 9)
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
        // A level with nothing in it is still worth showing — it is the
        // evidence that there are no errors — but it should not invite a tap.
        .disabled(count == 0 && !isSelected)
        .opacity(count == 0 && !isSelected ? 0.45 : 1)
    }
}

/// A menu of label values, with "all" as the first entry. A menu rather than a
/// wheel picker: there can be twenty-five containers, and a wheel makes you
/// scroll through them one at a time.
private struct FilterMenu: View {
    @Environment(\.palette) private var palette

    let label: String
    let selection: String?
    let options: [String]
    let emptyTitle: String
    let onSelect: (String?) -> Void

    var body: some View {
        Menu {
            Button(emptyTitle) { onSelect(nil) }
            if !options.isEmpty {
                Divider()
                ForEach(options, id: \.self) { option in
                    Button(option) { onSelect(option) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(selection ?? emptyTitle)
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(palette.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Metrics.innerCorner, style: .continuous)
                    .fill(palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.innerCorner, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: Metrics.hairline)
            )
        }
        .accessibilityLabel(label)
        .accessibilityValue(selection ?? emptyTitle)
    }
}

/// The four windows the log view offers, as a type rather than four tagged
/// `TimeInterval` literals in a picker.
enum LogRange: String, CaseIterable, Identifiable {
    case hour
    case sixHours
    case day
    case week

    var id: String { rawValue }

    var seconds: TimeInterval {
        switch self {
        case .hour: 3_600
        case .sixHours: 21_600
        case .day: 86_400
        case .week: 604_800
        }
    }

    var label: String {
        switch self {
        case .hour: "1h"
        case .sixHours: "6h"
        case .day: "24h"
        case .week: "7d"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .hour: "Last hour"
        case .sixHours: "Last 6 hours"
        case .day: "Last 24 hours"
        case .week: "Last 7 days"
        }
    }

    /// The monitor stores a `TimeInterval`, so a stored value that is not one
    /// of these falls back to the nearest offered window rather than leaving
    /// the control with nothing selected.
    static func matching(_ interval: TimeInterval) -> LogRange {
        allCases.min { abs($0.seconds - interval) < abs($1.seconds - interval) } ?? .day
    }
}

/// Log timestamps, to the millisecond. Two lines a millisecond apart is the
/// difference between a cause and a coincidence, so the row shows it.
///
/// Statics for the same reason as `Timestamps` in the core: a formatter is
/// expensive to build and one of these is hit once per row.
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

