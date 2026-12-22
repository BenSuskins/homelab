import HomelabCore
import SwiftUI

struct HealthView: View {
    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize

    @State private var isShowingProfile = false

    private var monitor: HealthMonitor { session.healthMonitor }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if session.displays("prometheus.services") || session.displays("prometheus.hosts") {
                    windowPicker
                    if let failure = monitor.failure {
                        RequestFailure(message: failure.displayMessage) { await monitor.refresh() }
                        if !monitor.snapshot.isEmpty {
                            OffTailnetNotice(detail: "Showing the last successful reading")
                        }
                    }
                    if !monitor.snapshot.isEmpty { statusStrip }
                    if let issue = monitor.snapshot.serviceReadIssue {
                        Label(issue.message, systemImage: "exclamationmark.circle")
                            .font(Typeface.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                    if monitor.snapshot.isEmpty {
                        if monitor.isRefreshing { ProgressView("Loading health…") }
                        else if monitor.failure == nil && monitor.snapshot.serviceReadIssue == nil {
                            EmptyState(title: "No health data", message: "Prometheus reports no hosts or services.")
                        }
                    } else if session.displays("prometheus.hosts") {
                        section("Hosts") { hosts }
                    }
                }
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
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 28)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .toolbar(.hidden, for: .navigationBar)
        .screenBackground()
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(title: "Health", profileAction: { isShowingProfile = true })
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 2)
                .padding(.bottom, 8)
                .background(palette.canvas)
        }
        .refreshable {
            await monitor.refresh()
        }
        .task {
            await monitor.refresh()
        }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }

    // MARK: Status

    private var windowPicker: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                rangePicker
                Spacer(minLength: 0)
                readAge
            }
            VStack(alignment: .leading, spacing: 6) {
                rangePicker
                readAge
            }
        }
    }

    private var rangePicker: some View {
        HStack(spacing: 2) {
            ForEach(MetricWindow.allCases) { window in
                let selected = monitor.window == window
                Button {
                    Task { await monitor.select(window) }
                } label: {
                    Text(window.label)
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(selected ? palette.accent : palette.textSecondary)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(selected ? palette.accentMuted : .clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(window.longLabel)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(palette.surface, in: Capsule())
    }

    @ViewBuilder
    private var readAge: some View {
        if monitor.isRefreshing {
            ProgressView().controlSize(.mini).tint(palette.textTertiary)
        } else if let refreshed = monitor.snapshot.lastRefreshedAt {
            Text(RelativeTime.ago(refreshed))
                .font(Typeface.footnote)
                .foregroundStyle(palette.textSecondary)
        }
    }

    @ViewBuilder
    private var statusStrip: some View {
        if textSize.isAccessibilitySize {
            VStack(spacing: 10) {
                serviceTile
                reportingTile
                peakTile
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    serviceTile.frame(minWidth: 100)
                    reportingTile.frame(minWidth: 100)
                    peakTile.frame(minWidth: 100)
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    serviceTile
                    reportingTile
                    peakTile
                }
            }
        }
    }

    private var serviceTile: some View {
        DashboardTile(
            title: monitor.snapshot.services.isEmpty ? "Services unavailable" : "Services up",
            value: monitor.snapshot.serviceCountLabel,
            symbol: "square.stack.3d.up",
            tint: monitor.snapshot.downCount > 0 ? palette.negative : palette.accent
        )
    }

    private var reportingTile: some View {
        DashboardTile(
            title: "Hosts reporting",
            value: "\(monitor.snapshot.reportingCount)/\(monitor.snapshot.hosts.count)",
            symbol: "server.rack",
            tint: monitor.snapshot.strainedHosts.isEmpty ? palette.inProgress : palette.warning
        )
    }

    private var peakTile: some View {
        let peak = monitor.history.peak(.memory)
        let severity = peak.map { MetricKind.memory.severity(for: $0.value) } ?? .nominal
        return DashboardTile(
            title: "Peak memory",
            value: peak.map { MetricKind.memory.format($0.value) } ?? "—",
            symbol: "memorychip",
            tint: severity == .nominal ? palette.accent : palette.color(for: severity)
        )
    }

    // MARK: Sections

    private var hosts: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(Array(monitor.snapshot.hosts.prefix(session.options("prometheus.hosts")?.limit ?? Int.max).enumerated()), id: \.element.id) { index, host in
                    if index > 0 { Divider().overlay(palette.border).padding(.leading, 60).padding(.trailing, 16) }
                    NavigationLink(value: HealthDestination.host(host.host)) {
                        HostCard(host: host, history: monitor.history)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(title)
            content()
        }
    }
}

private struct HostCard: View {
    let host: HostHealth
    let history: HealthHistory
    @Environment(\.palette) private var palette

    var body: some View {
        let tint = host.isReporting ? palette.color(for: host.severity) : palette.textTertiary
        return HStack(alignment: .center, spacing: 12) {
            DashboardIcon(symbol: "server.rack", tint: tint)
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        name
                        Spacer(minLength: 0)
                        Pill(text: statusLabel, tint: tint)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        name
                        Pill(text: statusLabel, tint: tint)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        readings
                        Spacer(minLength: 0)
                        trend
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        readings
                        trend
                    }
                }
            }
            Image(systemName: "chevron.right")
                .font(Typeface.footnote.weight(.semibold))
                .foregroundStyle(palette.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 76)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows host metrics and services")
    }

    private var name: some View {
        Text(host.host)
            .font(Typeface.headline)
            .foregroundStyle(palette.textPrimary)
    }

    private var readings: some View {
        Text(host.severity == .nominal
             ? "CPU \(host.reading(.cpu).map(MetricKind.cpu.format) ?? "—") · Memory \(host.reading(.memory).map(MetricKind.memory.format) ?? "—")"
             : host.pressureDetail)
            .font(Typeface.footnote.monospacedDigit())
            .foregroundStyle(palette.textSecondary)
    }

    private var trend: some View {
        Sparkline(points: history.series(.cpu, host: host.host)?.points ?? [], tint: palette.accent, height: 18)
            .frame(width: 44, height: 18)
            .accessibilityLabel("CPU trend")
    }

    private var statusLabel: String {
        guard host.isReporting else { return "No data" }
        return host.severity == .nominal ? "Healthy" : host.severity.rawValue.capitalized
    }
}

struct HostDetailView: View {
    let hostName: String
    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var isShowingProfile = false

    private var monitor: HealthMonitor { session.healthMonitor }
    private var host: HostHealth? { monitor.snapshot.hosts.first { $0.host == hostName } }
    private var hostServices: [ServiceHealth] { monitor.snapshot.services.filter { $0.host == hostName }.sorted { $0.name < $1.name } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let host {
                    hostStatus(host)
                    VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                        SectionHeader("Resource history") {
                            Text("\(monitor.window.label) · current")
                                .font(Typeface.footnote)
                                .foregroundStyle(palette.textTertiary)
                        }
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: textSize.isAccessibilitySize ? 1 : 2),
                            spacing: 12
                        ) {
                            ForEach(MetricKind.allCases) { kind in
                                ResourceMetricTile(
                                    kind: kind,
                                    value: host.reading(kind),
                                    points: monitor.history.series(kind, host: hostName)?.points ?? []
                                )
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                        SectionHeader("Services")
                        if let issue = monitor.snapshot.serviceReadIssue {
                            EmptyState(title: "Service readings unavailable", message: issue.message)
                        } else {
                            ServiceGroupCard(host: hostName, services: hostServices)
                        }
                    }
                } else {
                    EmptyState(title: "Host unavailable", message: "No current health data is available for \(hostName).")
                }
                NavigationLink(value: HealthDestination.logs(hostName)) {
                    DashboardLinkLabel(
                        title: "View this host’s logs",
                        detail: "Search recent events for \(hostName)",
                        symbol: "doc.text.magnifyingglass"
                    )
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        .toolbar(.hidden, for: .navigationBar)
        .screenBackground()
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(
                title: hostName,
                backTitle: "Health",
                onBack: { dismiss() },
                profileAction: { isShowingProfile = true }
            )
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 2)
                .padding(.bottom, 8)
                .background(palette.canvas)
        }
        .task { await monitor.refresh() }
        .refreshable { await monitor.refresh() }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }

    private func hostStatus(_ host: HostHealth) -> some View {
        let tint = host.isReporting ? palette.color(for: host.severity) : palette.textTertiary
        let title: String = if host.isReporting {
            switch host.severity {
            case .nominal: "Host healthy"
            case .warning: "Resource warning"
            case .critical: "Critical readings"
            }
        } else {
            "No readings available"
        }
        return Card(padding: 16) {
            HStack(spacing: 12) {
                DashboardIcon(symbol: "server.rack", tint: tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    Text(hostStatusDetail(host))
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minHeight: 44)
        }
    }

    private func hostStatusDetail(_ host: HostHealth) -> String {
        guard host.isReporting else { return "Waiting for host metrics" }
        return host.severity == .nominal ? "Reporting now" : host.pressureDetail
    }

}

private struct ResourceMetricTile: View {
    let kind: MetricKind
    let value: Double?
    let points: [MetricPoint]

    @Environment(\.palette) private var palette

    var body: some View {
        let severity = value.map(kind.severity(for:)) ?? .nominal
        let tint = severity == .nominal ? metricTint : palette.color(for: severity)
        return DashboardTile(
            title: kind.title,
            value: value.map(kind.format) ?? "—",
            symbol: symbol,
            tint: tint,
            trend: points
        )
    }

    private var symbol: String {
        switch kind {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        case .load: "waveform.path.ecg"
        }
    }

    private var metricTint: Color {
        switch kind {
        case .cpu, .disk: palette.accent
        case .memory, .load: palette.inProgress
        }
    }
}

/// The services on one host, as a dense grid of dots. Twenty-five services in
/// a list is four screens; as a grid it is one glance.
private struct ServiceGroupCard: View {
    let host: String
    let services: [ServiceHealth]

    @Environment(\.palette) private var palette

    private let columns = [GridItem(.adaptive(minimum: 240), spacing: 12)]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(host)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Pill(
                        text: statusText,
                        tint: statusTint
                    )
                }

                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    ForEach(services) { service in
                        HStack(spacing: 6) {
                            StatusDot(colour: palette.color(isUp: service.isUp), size: 8)
                            Text(service.name)
                                .font(Typeface.caption)
                                .foregroundStyle(
                                    service.isUp ? palette.textSecondary : palette.textPrimary
                                )
                            Spacer(minLength: 0)
                            Text(service.isUp ? "Up" : "Down")
                                .font(Typeface.footnote)
                                .foregroundStyle(palette.color(isUp: service.isUp))
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private var downCount: Int { services.filter { !$0.isUp }.count }

    private var statusText: String {
        if services.isEmpty { return "No readings" }
        return downCount == 0 ? "All up" : "\(downCount) down"
    }

    private var statusTint: Color {
        if services.isEmpty { return palette.textSecondary }
        return downCount == 0 ? palette.positive : palette.negative
    }
}
