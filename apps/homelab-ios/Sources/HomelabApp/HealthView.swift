import HomelabCore
import SwiftUI

/// Laid out on the grammar in `docs/grafana-dashboard-style.md` — a status
/// strip first, answering "is this thing OK right now" without interpretation,
/// then topic sections, then the detail — so the phone reads like the
/// dashboards it is a companion to.
///
/// What it stopped being is a snapshot. Every number on it is the last point of
/// a line that is drawn directly underneath, over a window you choose, which is
/// the difference between "memory is at 82%" and "memory has been climbing all
/// afternoon".
struct HealthView: View {
    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette

    @State private var isShowingProfile = false

    private var monitor: HealthMonitor { session.healthMonitor }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                windowPicker
                if let failure = monitor.failure {
                    RequestFailure(message: failure.displayMessage) { await monitor.refresh() }
                    if !monitor.snapshot.isEmpty {
                        OffTailnetNotice(detail: "Showing the last successful reading")
                    }
                }
                if monitor.snapshot.isEmpty {
                    if monitor.isRefreshing { ProgressView("Loading health…") }
                    else if monitor.failure == nil {
                        EmptyState(title: "No health data", message: "Prometheus reports no hosts or services.")
                    }
                } else {
                    statusStrip
                    section("Hosts") { hosts }
                }
                section("Logs") {
                    NavigationLink(value: HealthDestination.logs(nil)) {
                        Card(padding: 0) {
                            HStack(spacing: 10) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .foregroundStyle(palette.accent)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Search and filter logs")
                                        .font(Typeface.caption.weight(.semibold))
                                        .foregroundStyle(palette.textPrimary)
                                    Text("All hosts · all services · 24 hours")
                                        .font(Typeface.footnote)
                                        .foregroundStyle(palette.textSecondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(Typeface.footnote.weight(.semibold))
                                    .foregroundStyle(palette.textTertiary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .frame(minHeight: 52)
                        }
                    }
                    .buttonStyle(.plain)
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
        HStack(spacing: 5) {
            ForEach(MetricWindow.allCases) { window in
                Button {
                    Task { await monitor.select(window) }
                } label: {
                    Text(window.label)
                        .font(Typeface.caption.weight(.medium))
                        .foregroundStyle(monitor.window == window ? palette.textPrimary : palette.textSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .background {
                            Capsule()
                                .fill(monitor.window == window ? palette.surfaceRaised : .clear)
                        }
                        .overlay {
                            Capsule()
                                .strokeBorder(palette.border, lineWidth: Metrics.hairline)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(window.longLabel)
                .accessibilityAddTraits(monitor.window == window ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private var readAge: some View {
        if monitor.isRefreshing {
                ProgressView().controlSize(.mini).tint(palette.textTertiary)
            } else if let refreshed = monitor.snapshot.lastRefreshedAt {
                Text(RelativeTime.ago(refreshed))
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textTertiary)
        }
    }

    private var statusStrip: some View {
        LazyVGrid(
            columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
            spacing: 6
        ) {
            HealthOverviewMetric(
                value: "\(monitor.snapshot.upCount)/\(monitor.snapshot.services.count)",
                label: "Services up",
                tint: monitor.snapshot.services.isEmpty ? nil : (monitor.snapshot.downCount == 0 ? palette.positive : palette.negative)
            )
            HealthOverviewMetric(
                value: "\(monitor.snapshot.hosts.filter(\.isReporting).count)/\(monitor.snapshot.hosts.count)",
                label: "Hosts reporting",
                tint: monitor.snapshot.strainedHosts.isEmpty ? palette.positive : palette.warning
            )
            peakTile
        }
    }

    private var peakTile: some View {
        let peak = monitor.history.peak(.memory)

        return HealthOverviewMetric(
            value: peak.map { MetricKind.memory.format($0.value) } ?? "—",
            label: "Peak memory",
            tint: peak.map { palette.color(for: MetricKind.memory.severity(for: $0.value)) }
        )
    }

    // MARK: Sections

    private var hosts: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(Array(monitor.snapshot.hosts.enumerated()), id: \.element.id) { index, host in
                    if index > 0 { Divider().overlay(palette.border) }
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

private struct HealthOverviewMetric: View {
    let value: String
    let label: String
    let tint: Color?

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(Typeface.metric(18))
                .foregroundStyle(tint ?? palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(Typeface.footnote)
                .foregroundStyle(palette.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
        .padding(.horizontal, 9)
        .background(
            RoundedRectangle(cornerRadius: Metrics.innerCorner, style: .continuous)
                .fill(palette.surfaceRaised)
        )
        .accessibilityElement(children: .combine)
    }
}

/// A compact host row. The full resource history lives on its own page.
private struct HostCard: View {
    let host: HostHealth
    let history: HealthHistory
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(colour: palette.color(for: host.severity), size: 7)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(host.host)
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(palette.textPrimary)
                    Spacer(minLength: 2)
                    Pill(
                        text: statusLabel,
                        tint: palette.color(for: host.severity)
                    )
                }
                HStack(spacing: 10) {
                    Text("CPU \(host.reading(.cpu).map(MetricKind.cpu.format) ?? "—")")
                    Text("Memory \(host.reading(.memory).map(MetricKind.memory.format) ?? "—")")
                    Spacer(minLength: 0)
                }
                .font(Typeface.footnote.monospacedDigit())
                .foregroundStyle(palette.textSecondary)
            }
            Sparkline(
                points: history.series(.cpu, host: host.host)?.points ?? [],
                tint: palette.accent,
                height: 22
            )
            .frame(width: 44, height: 22)
            Image(systemName: "chevron.right")
                .font(Typeface.footnote.weight(.semibold))
                .foregroundStyle(palette.textTertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 66)
        .accessibilityHint("Shows host metrics and services")
    }

    private var statusLabel: String {
        guard host.isReporting else { return "No data" }
        return host.severity == .nominal ? "Healthy" : "Issue"
    }
}

struct HostDetailView: View {
    let hostName: String
    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var isShowingProfile = false

    private var monitor: HealthMonitor { session.healthMonitor }
    private var host: HostHealth? { monitor.snapshot.hosts.first { $0.host == hostName } }
    private var hostServices: [ServiceHealth] { monitor.snapshot.services.filter { $0.host == hostName }.sorted { $0.name < $1.name } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let host {
                    Card {
                        HStack(spacing: 9) {
                            StatusDot(colour: palette.color(for: host.severity), size: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(host.isReporting ? "Host healthy" : "No readings available")
                                    .font(Typeface.caption.weight(.semibold))
                                    .foregroundStyle(palette.color(for: host.severity))
                                Text(host.isReporting ? "Reporting now" : "Waiting for host metrics")
                                    .font(Typeface.footnote)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                        SectionHeader("Resource history") {
                            Text("\(monitor.window.label) · current")
                                .font(Typeface.footnote)
                                .foregroundStyle(palette.textTertiary)
                        }
                        Card(padding: 12) {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                                ForEach(MetricKind.allCases) { kind in
                                    ResourceMetricTile(
                                        kind: kind,
                                        value: host.reading(kind),
                                        points: monitor.history.series(kind, host: hostName)?.points ?? []
                                    )
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                        SectionHeader("Services")
                        ServiceGroupCard(host: hostName, services: hostServices)
                    }
                } else {
                    EmptyState(title: "Host unavailable", message: "No current health data is available for \(hostName).")
                }
                NavigationLink(value: HealthDestination.logs(hostName)) {
                    Card(padding: 0) {
                        HStack(spacing: 10) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .foregroundStyle(palette.accent)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("View this host’s logs")
                                    .font(Typeface.caption.weight(.semibold))
                                    .foregroundStyle(palette.textPrimary)
                                Text("Search recent events for \(hostName)")
                                    .font(Typeface.footnote)
                                    .foregroundStyle(palette.textSecondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(Typeface.footnote.weight(.semibold))
                                .foregroundStyle(palette.textTertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(minHeight: 52)
                    }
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
}

private struct ResourceMetricTile: View {
    let kind: MetricKind
    let value: Double?
    let points: [MetricPoint]

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value.map(kind.format) ?? "—")
                .font(Typeface.metric(18))
                .foregroundStyle(value.map { palette.color(for: kind.severity(for: $0)) } ?? palette.textTertiary)
            Text(kind.title)
                .font(Typeface.footnote)
                .foregroundStyle(palette.textSecondary)
            if points.count > 1 {
                Sparkline(points: points, tint: palette.accent, height: 24)
            } else {
                Text("No history for this range")
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceRaised, in: RoundedRectangle(cornerRadius: Metrics.innerCorner, style: .continuous))
    }
}

/// The services on one host, as a dense grid of dots. Twenty-five services in
/// a list is four screens; as a grid it is one glance.
private struct ServiceGroupCard: View {
    let host: String
    let services: [ServiceHealth]

    @Environment(\.palette) private var palette

    private let columns = [GridItem(.adaptive(minimum: 240), spacing: 6)]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(host)
                        .font(Typeface.body)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    let down = services.filter { !$0.isUp }.count
                    Pill(
                        text: down == 0 ? "all up" : "\(down) down",
                        tint: down == 0 ? palette.positive : palette.negative
                    )
                }

                LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                    ForEach(services) { service in
                        HStack(spacing: 6) {
                            StatusDot(colour: palette.color(isUp: service.isUp), size: 6)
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
}
