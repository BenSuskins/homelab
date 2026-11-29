import HomelabCore
import SwiftUI

/// A compact command-centre overview with direct paths to operational detail.
struct HomeView: View {
    @Environment(AppState.self) private var state
    @Environment(Session.self) private var session
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.palette) private var palette

    @State private var isShowingProfile = false

    private var health: HealthMonitor { session.healthMonitor }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                overview
                if let alert { attention(alert) }
                section("At a glance") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: Metrics.cardSpacing) {
                        summaryTile("Hosts", value: "\(health.snapshot.hosts.count)", detail: "\(health.snapshot.strainedHosts.count) need attention", symbol: "server.rack", action: { navigation.openHealth() })
                        summaryTile("Services", value: "\(health.snapshot.upCount)/\(health.snapshot.services.count)", detail: "\(health.snapshot.downCount) unavailable", symbol: "heart.text.square", action: { navigation.openHealth() })
                        summaryTile("Workflows", value: "\(state.snapshot.runRows.filter { $0.status.isActive }.count)", detail: "\(state.snapshot.runRows.count) tracked", symbol: "arrow.triangle.2.circlepath", action: { navigation.openDeployments() })
                        summaryTile("Open PRs", value: "\(state.snapshot.pullRequests.count)", detail: "\(state.mergeablePullRequests.count) ready", symbol: "arrow.trianglehead.pull", action: { navigation.openDeployments() })
                    }
                }
                section("Latest update") {
                    if let row = state.snapshot.runRows.first(where: { $0.workflow == .update }) {
                        WorkflowCard(row: row, history: state.runHistory(for: row.workflow))
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 28)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.large)
        .screenBackground()
        .refreshable {
            state.invalidateHistory()
            await state.refresh()
            await health.refresh()
        }
        .task { await health.refresh() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ProfileButton { isShowingProfile = true }
            }
        }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }

    private var overview: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 9) {
                    StatusDot(colour: overviewTint, size: 9, isPulsing: state.snapshot.hasActiveRun)
                    Text(overviewTitle).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                    Spacer()
                    if state.isRefreshing || health.isRefreshing { ProgressView().controlSize(.mini) }
                }
                Text("\(health.snapshot.hosts.count) hosts · \(health.snapshot.upCount) of \(health.snapshot.services.count) services up · \(state.snapshot.pullRequests.count) open PRs")
                    .font(Typeface.caption).foregroundStyle(palette.textSecondary)
                if let refreshed = health.snapshot.lastRefreshedAt {
                    Text("Health updated \(RelativeTime.ago(refreshed))")
                        .font(Typeface.footnote).foregroundStyle(palette.textTertiary)
                }
                if let error = state.snapshot.errorMessage, state.actionFailure == nil {
                    RequestFailure(message: error) { await state.refresh() }
                }
                if let error = state.actionFailure?.displayMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(Typeface.caption)
                            .foregroundStyle(palette.negative)
                        Spacer(minLength: 4)
                        Button("Dismiss") { state.clearActionFailure() }
                            .font(Typeface.caption)
                            .frame(minHeight: 44)
                    }
                }
            }
        }
    }

    private var overviewTitle: String {
        if !health.snapshot.downServices.isEmpty { return "\(health.snapshot.downServices.count) services need attention" }
        if !health.snapshot.strainedHosts.isEmpty { return "\(health.snapshot.strainedHosts.count) hosts need attention" }
        if state.snapshot.runRows.contains(where: { $0.status == .failed }) { return "A workflow needs attention" }
        if health.snapshot.isEmpty { return health.isRefreshing ? "Loading homelab…" : "Health status unavailable" }
        return "Homelab is healthy"
    }

    private var overviewTint: Color {
        if !health.snapshot.downServices.isEmpty { return palette.negative }
        if !health.snapshot.strainedHosts.isEmpty { return palette.warning }
        return health.snapshot.isEmpty ? palette.textTertiary : palette.positive
    }

    private enum Attention {
        case service(ServiceHealth)
        case host(HostHealth)
        case workflow(RunRow)
    }

    private var alert: Attention? {
        if let service = health.snapshot.downServices.first { return .service(service) }
        if let host = health.snapshot.strainedHosts.first { return .host(host) }
        if let workflow = state.snapshot.runRows.first(where: { $0.status == .failed }) { return .workflow(workflow) }
        return nil
    }

    @ViewBuilder private func attention(_ alert: Attention) -> some View {
        section("Needs attention") {
            Card {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(palette.warning)
                    VStack(alignment: .leading, spacing: 3) {
                        switch alert {
                        case .service(let service):
                            Text("\(service.name) is down").font(Typeface.body).foregroundStyle(palette.textPrimary)
                            Text(service.host).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                        case .host(let host):
                            Text("\(host.host) needs attention").font(Typeface.body).foregroundStyle(palette.textPrimary)
                            Text("Review host readings and services").font(Typeface.caption).foregroundStyle(palette.textSecondary)
                        case .workflow(let row):
                            Text("\(row.workflow.displayName) failed").font(Typeface.body).foregroundStyle(palette.textPrimary)
                            Text(row.subtitle()).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                        }
                    }
                    Spacer(minLength: 4)
                    switch alert {
                    case .service(let service):
                        Button("Logs") { navigation.openHealth(.logs(service.host)) }.font(Typeface.caption.weight(.semibold))
                    case .host(let host):
                        Button("Details") { navigation.openHealth(.host(host.host)) }.font(Typeface.caption.weight(.semibold))
                    case .workflow:
                        Button("Open") { navigation.openDeployments() }.font(Typeface.caption.weight(.semibold))
                    }
                }
                .frame(minHeight: 44)
            }
        }
    }

    private func summaryTile(_ title: String, value: String, detail: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Label(title, systemImage: symbol).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                    Text(value).font(Typeface.headline.monospacedDigit()).foregroundStyle(palette.textPrimary)
                    Text(detail).font(Typeface.footnote).foregroundStyle(palette.textTertiary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens \(title.lowercased())")
    }

    @ViewBuilder private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) { SectionHeader(title); content() }
    }
}

/// One workflow: what it is doing now, what it has been doing, and the button
/// that starts or stops it.
struct WorkflowCard: View {
    let row: RunRow
    let history: RunHistory?

    @Environment(AppState.self) private var state
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                header

                if let history, !history.bars.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        RunDurationChart(bars: history.bars)
                        footer(history)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            StatusDot(
                colour: palette.color(for: row.status),
                size: 8,
                isPulsing: row.status.isActive
            )

            Link(destination: row.run?.url ?? state.repository.actionsURL) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.workflow.displayName)
                        .font(Typeface.body)
                        .foregroundStyle(palette.textPrimary)
                    Text(row.workflow.summary)
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.textSecondary)
                    Text(row.subtitle())
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textTertiary)
                }
                .frame(minHeight: 44)
            }

            Spacer(minLength: 8)

            control
        }
    }

    private func footer(_ history: RunHistory) -> some View {
        HStack(spacing: 14) {
            if let rate = history.successRate {
                Text("\(Int((rate * 100).rounded()))% pass")
                    .font(Typeface.footnote)
                    .foregroundStyle(rate >= 0.9 ? palette.textSecondary : palette.warning)
            }
            if let median = history.medianDuration {
                Text("median \(RelativeTime.duration(median))")
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textSecondary)
            }
            TrendBadge(change: history.durationTrend, risingIsBad: true, threshold: 0.25)
            Spacer(minLength: 0)
            Text("last \(history.bars.count)")
                .font(Typeface.footnote)
                .foregroundStyle(palette.textTertiary)
        }
    }

    @ViewBuilder
    private var control: some View {
        if state.busyWorkflows.contains(row.workflow) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 30, height: 30)
                .tint(palette.textSecondary)
        } else if state.canCancel(row.workflow) {
            IconButton(symbol: "stop.fill", label: "Cancel \(row.workflow.displayName) run", tint: palette.negative) {
                Task { await state.cancel(row.workflow) }
            }
        } else {
            Button {
                Task { await state.trigger(row.workflow) }
            } label: {
                Label(row.workflow == .update ? "Run Update" : "Run", systemImage: "play.fill")
                    .font(Typeface.footnote.weight(.semibold))
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(palette.accentMuted))
            }
            .buttonStyle(.plain)
            .disabled(!state.canTrigger(row.workflow))
            .opacity(state.canTrigger(row.workflow) ? 1 : 0.55)
            .accessibilityLabel("Run \(row.workflow.displayName). \(row.workflow.summary). Face ID required.")
        }
    }
}

/// The last few runs across every workflow, newest first. The app's answer to
/// "what has this thing been doing" without opening github.com.
private struct ActivityTimeline: View {
    let entries: [ActivityHistory.TimelineEntry]

    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                // Indices rather than `enumerated()`: a key path into a tuple
                // is not a thing Swift has, and the divider needs the position.
                ForEach(entries.indices, id: \.self) { index in
                    if index > 0 {
                        Rectangle()
                            .fill(palette.border)
                            .frame(height: Metrics.hairline)
                    }
                    row(entries[index])
                }
            }
        }
    }

    private func row(_ entry: ActivityHistory.TimelineEntry) -> some View {
        Link(destination: entry.run.url) {
            HStack(spacing: 10) {
            StatusDot(colour: palette.color(for: entry.run.status), size: 6)

            Text(entry.workflow.displayName)
                .font(Typeface.caption)
                .foregroundStyle(palette.textPrimary)

            Text(RunStatusPresentation(entry.run.status).label)
                .font(Typeface.footnote)
                .foregroundStyle(palette.textSecondary)

            Spacer(minLength: 8)

            if let duration = entry.run.duration(now: Date()), !entry.run.status.isOpen {
                Text(RelativeTime.duration(duration))
                    .font(Typeface.footnote.monospacedDigit())
                    .foregroundStyle(palette.textTertiary)
            }

            if let started = entry.run.startedAt {
                Text(RelativeTime.ago(started))
                    .font(Typeface.footnote.monospacedDigit())
                    .foregroundStyle(palette.textTertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 44)
        }
    }
}

/// The avatar in the corner. It is both the way to the account sheet and the
/// answer to "which account is this phone acting as", which the app previously
/// never said anywhere.
struct ProfileButton: View {
    let action: () -> Void

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Button(action: action) {
            ZStack {
                Text("BS")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
            }
            .frame(width: 28, height: 28)
            .frame(width: 44, height: 44)
            .background(
                reduceTransparency ? AnyShapeStyle(palette.surfaceRaised) : AnyShapeStyle(.ultraThinMaterial),
                in: Circle()
            )
            .overlay {
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.72), palette.border.opacity(0.8), palette.border.opacity(0.45)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: Metrics.hairline
                    )
            }
            .shadow(color: .black.opacity(0.12), radius: 9, x: 0, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Profile and app settings")
    }

}
