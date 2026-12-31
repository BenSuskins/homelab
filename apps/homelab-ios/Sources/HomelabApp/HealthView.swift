import HomelabCore
import SwiftUI

struct HealthView: View {
    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette

    @State private var isShowingProfile = false

    private var health: HealthScreens { session.healthScreens }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if session.displays("prometheus.services") || session.displays("prometheus.hosts") { readings }
                if session.displays("loki.logs") {
                    section("Logs") {
                        NavigationLink(value: HealthDestination.logs(nil)) {
                            DashboardLinkLabel(
                                title: "Search and filter logs",
                                detail: "All hosts · all services · 24 hours",
                                symbol: "doc.text.magnifyingglass"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .screenMargins()
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .pinnedHeader {
            ScreenHeader(title: "Health", profileAction: { isShowingProfile = true })
        }
        .refreshable { await health.refresh() }
        .task { await health.refresh() }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }

    @ViewBuilder private var readings: some View {
        if let page = health.page { rangeAndAge(page) }
        if let failure = health.failure {
            RequestFailure(message: screenMessage(failure)) { await health.refresh() }
            if health.page != nil { OffTailnetNotice(detail: "Showing the last successful reading") }
        }
        if let page = health.page {
            if !page.tiles.isEmpty { TileGrid(tiles: page.tiles) }
            if let notice = page.notice {
                Label(notice, systemImage: "exclamationmark.circle")
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textSecondary)
            }
            if let empty = page.empty {
                EmptyState(title: empty.title, message: empty.message, symbol: empty.symbol)
            }
            if let hosts = page.hosts, session.displays("prometheus.hosts") {
                section(hosts.heading) { hostList(hosts.rows) }
            }
        } else if health.failure == nil || health.isRefreshing {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                SkeletonTileGrid(count: 4)
                section("Hosts") { SkeletonRows() }
            }
            .skeleton("Loading health")
        }
    }

    private func rangeAndAge(_ page: HealthPage) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                rangePicker(page.range)
                Spacer(minLength: 0)
                readAge(page)
            }
            VStack(alignment: .leading, spacing: 8) {
                rangePicker(page.range)
                readAge(page)
            }
        }
    }

    @ViewBuilder private func rangePicker(_ range: ScreenFilter) -> some View {
        if let selected = range.options.first(where: { $0.value == health.selectedRange }) {
            RangePicker(
                values: range.options, selection: selected, label: \.label, accessibilityLabel: \.spokenLabel
            ) { option in
                Task { await health.select(option) }
            }
        }
    }

    @ViewBuilder private func readAge(_ page: HealthPage) -> some View {
        if health.isRefreshing {
            ProgressView().controlSize(.mini).tint(palette.textTertiary)
        } else {
            Text(RelativeTime.ago(page.updatedAt))
                .font(Typeface.footnote)
                .foregroundStyle(palette.textSecondary)
        }
    }

    private func hostList(_ rows: [HealthPage.Row]) -> some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                let limit = session.options("prometheus.hosts")?.limit ?? Int.max
                ForEach(Array(rows.prefix(limit).enumerated()), id: \.element.id) { index, row in
                    if index > 0 { RowDivider(leading: Metrics.textInset(after: Metrics.iconBadge)) }
                    NavigationLink(value: HealthDestination.host(row.name)) { HostRow(row: row) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(title)
            content()
        }
    }
}

/// As many tiles side by side as fit, or one column at accessibility text sizes.
private struct TileGrid: View {
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    let tiles: [ScreenTile]

    var body: some View {
        LazyVGrid(columns: tileColumns(for: textSize), spacing: Metrics.cardSpacing) {
            ForEach(tiles) { DashboardTile($0, palette: palette) }
        }
    }
}

private struct SkeletonTileGrid: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let count: Int

    var body: some View {
        LazyVGrid(columns: tileColumns(for: textSize), spacing: Metrics.cardSpacing) {
            ForEach(0..<count, id: \.self) { _ in SkeletonTile(hasTrend: true) }
        }
    }
}

private func tileColumns(for textSize: DynamicTypeSize) -> [GridItem] {
    let width: GridItem.Size = textSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 140)
    return [GridItem(width, spacing: Metrics.cardSpacing)]
}

private struct HostRow: View {
    @Environment(\.palette) private var palette
    let row: HealthPage.Row

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            DashboardIcon(symbol: "server.rack", tint: palette.color(forTone: row.status.tone))
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        name
                        Spacer(minLength: 0)
                        StatusPill(status: row.status)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        name
                        StatusPill(status: row.status)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Metrics.rowSpacing) {
                        detail
                        Spacer(minLength: 0)
                        trend
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        detail
                        trend
                    }
                }
            }
            RowAccessory()
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, Metrics.rowPadding)
        .frame(minHeight: 76)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows host metrics and services")
    }

    private var name: some View {
        Text(row.name)
            .font(Typeface.headline)
            .foregroundStyle(palette.textPrimary)
    }

    private var detail: some View {
        Text(row.detail)
            .font(Typeface.footnote.monospacedDigit())
            .foregroundStyle(palette.textSecondary)
    }

    private var trend: some View {
        Sparkline(points: row.line, tint: palette.accent, height: 18)
            .frame(width: 44, height: 18)
            .accessibilityLabel("CPU trend")
    }
}

private struct StatusPill: View {
    @Environment(\.palette) private var palette
    let status: ScreenStatus

    var body: some View { Pill(text: status.label, tint: palette.color(forTone: status.tone)) }
}

struct HostDetailView: View {
    let hostName: String
    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette
    @State private var page: HostPage?
    @State private var failure: String?
    @State private var isShowingProfile = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let failure { RequestFailure(message: failure) { await load() } }
                if let page {
                    content(page)
                } else if failure == nil {
                    VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                        Card { SkeletonLabel() }
                        SkeletonTileGrid(count: 4)
                    }
                    .skeleton("Loading host")
                }
                NavigationLink(value: HealthDestination.logs(hostName)) {
                    DashboardLinkLabel(
                        title: "View this host’s logs",
                        detail: "Search recent events for \(hostName)",
                        symbol: "doc.text.magnifyingglass"
                    )
                }.buttonStyle(.plain)
            }
            .screenMargins()
        }
        .scrollIndicators(.hidden)
        .pushedScreen(hostName, profileAction: { isShowingProfile = true })
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }

    private func load() async {
        do {
            page = try await session.healthScreens.host(hostName) ?? page
            failure = nil
        } catch {
            if !Task.isCancelled { failure = screenMessage(error) }
        }
    }

    @ViewBuilder private func content(_ page: HostPage) -> some View {
        if let empty = page.empty {
            EmptyState(title: empty.title, message: empty.message, symbol: empty.symbol)
        }
        if let summary = page.summary { summaryCard(summary) }
        if let history = page.history {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader(history.heading) {
                    Text(history.detail)
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.textTertiary)
                }
                TileGrid(tiles: history.tiles)
            }
        }
        if let services = page.services {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader(services.heading)
                if let empty = services.empty {
                    EmptyState(title: empty.title, message: empty.message, symbol: empty.symbol)
                } else {
                    ServiceCard(services: services)
                }
            }
        }
    }

    private func summaryCard(_ summary: HostPage.Summary) -> some View {
        Card {
            HStack(spacing: 12) {
                DashboardIcon(symbol: "server.rack", tint: palette.color(forTone: summary.tone))
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.title)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    Text(summary.detail)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minHeight: 44)
        }
    }
}

/// The services on one host, as a dense grid of dots. Twenty-five services in
/// a list is four screens; as a grid it is one glance.
private struct ServiceCard: View {
    @Environment(\.palette) private var palette
    let services: HostPage.Services

    private let columns = [GridItem(.adaptive(minimum: 240), spacing: 12)]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                HStack {
                    Text(services.title)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    StatusPill(status: services.status)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(services.rows) { service in
                        let tint = palette.color(forTone: service.status.tone)
                        HStack(spacing: 8) {
                            StatusDot(colour: tint, size: 8)
                            Text(service.name)
                                .font(Typeface.caption)
                                .foregroundStyle(palette.textPrimary)
                            Spacer(minLength: 0)
                            Text(service.status.label)
                                .font(Typeface.footnote)
                                .foregroundStyle(tint)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}
