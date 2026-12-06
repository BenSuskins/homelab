import HomelabCore
import SwiftUI

/// A compact command-centre overview with direct paths to operational detail.
struct HomeView: View {
    @Environment(AppState.self) private var state
    @Environment(Session.self) private var session
    @Environment(AppNavigation.self) private var navigation
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize

    @State private var isShowingProfile = false

    private var health: HealthMonitor { session.healthMonitor }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let alert { attention(alert) }
                overview
                summaryGrid
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    SectionHeader("Latest workflow") {
                        Button {
                            navigation.openDeployments()
                        } label: {
                            HStack(spacing: 4) {
                                Text("All workflows")
                                Image(systemName: "chevron.right")
                                    .font(Typeface.footnote.weight(.semibold))
                            }
                            .font(Typeface.footnote.weight(.medium))
                            .foregroundStyle(palette.accent)
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                    }
                    if let row = state.snapshot.runRows.first(where: { $0.workflow == .update }) {
                        latestWorkflow(row)
                    }
                }
                mediaPreview
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 28)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .toolbar(.hidden, for: .navigationBar)
        .screenBackground()
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(title: "Home", profileAction: { isShowingProfile = true })
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 2)
                .padding(.bottom, 8)
                .background(palette.canvas)
        }
        .refreshable {
            state.invalidateHistory()
            async let status: Void = state.refresh()
            async let healthRefresh: Void = health.refresh()
            _ = await (status, healthRefresh)
        }
        .task { await health.refresh() }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }

    private var summaryGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: textSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: 12) {
            summaryTile(
                "Hosts", value: "\(health.snapshot.hosts.filter(\.isReporting).count)/\(health.snapshot.hosts.count)",
                detail: health.snapshot.strainedHosts.isEmpty ? "Healthy" : "\(health.snapshot.strainedHosts.count) need attention",
                symbol: "server.rack", tint: palette.accent
            ) { navigation.openHealth() }
            summaryTile(
                "Services", value: health.snapshot.serviceCountLabel,
                detail: health.snapshot.services.isEmpty ? "Unavailable" : (health.snapshot.downCount == 0 ? "All up" : "\(health.snapshot.downCount) need attention"),
                symbol: "square.stack.3d.up", tint: palette.inProgress
            ) { navigation.openHealth() }
            summaryTile(
                "Workflows", value: "\(state.snapshot.runRows.count)",
                detail: "\(state.snapshot.runRows.filter { $0.status.isActive }.count) active",
                symbol: "arrow.triangle.2.circlepath", tint: .orange
            ) { navigation.openDeployments() }
            summaryTile(
                "Pull requests", value: "\(state.snapshot.pullRequests.count)",
                detail: "\(state.mergeablePullRequests.count) ready",
                symbol: "arrow.trianglehead.pull", tint: .pink
            ) { navigation.openDeployments() }
        }
    }

    private var overview: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    DashboardIcon(symbol: "waveform.path.ecg", tint: overviewTint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(overviewTitle)
                            .font(Typeface.headline)
                            .foregroundStyle(palette.textPrimary)
                        if let refreshed = health.snapshot.lastRefreshedAt {
                            Text("Updated \(RelativeTime.ago(refreshed))")
                                .font(Typeface.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if state.isRefreshing || health.isRefreshing { ProgressView().controlSize(.mini) }
                }
                .frame(minHeight: 44)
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
        if health.snapshot.services.isEmpty { return "Hosts healthy · services unavailable" }
        return "All systems healthy"
    }

    private var overviewTint: Color {
        if !health.snapshot.downServices.isEmpty { return palette.negative }
        if !health.snapshot.strainedHosts.isEmpty { return palette.warning }
        return health.snapshot.services.isEmpty ? palette.textTertiary : palette.positive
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

    private func summaryTile(
        _ title: String, value: String, detail: String, symbol: String, tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            DashboardTile(title: title, value: value, symbol: symbol, tint: tint, detail: detail)
        }
        .buttonStyle(.plain)
    }

    private func latestWorkflow(_ row: RunRow) -> some View {
        let tint = palette.color(for: row.status)
        return Card(padding: 16) {
            HStack(spacing: 12) {
                DashboardIcon(symbol: row.presentation.symbolName, tint: tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.workflow.displayName)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    Text(compactSubtitle(for: row))
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Pill(text: row.presentation.label.capitalized, tint: tint)
            }
            .frame(minHeight: 44)
        }
    }

    private func compactSubtitle(for row: RunRow) -> String {
        if row.status.isOpen { return row.subtitle() }
        guard let date = row.run?.finishedAt ?? row.run?.startedAt else {
            return row.presentation.label.capitalized
        }
        return "\(row.presentation.label.capitalized) · \(RelativeTime.ago(date))"
    }

    private var mediaPreview: some View {
        section("Media requests") {
            Button {
                if media.isSignedIn { navigation.openMediaRequests() }
                else { navigation.selectedTab = .media }
            } label: {
                DashboardLinkLabel(title: mediaSummary, detail: mediaDetail, symbol: "play.rectangle.on.rectangle")
            }
            .buttonStyle(.plain)
        }
    }

    private var activeMediaRequests: [SeerrRequest] {
        media.requestSummaryRequests.filter { $0.status == 1 || $0.status == 2 }
    }

    private var mediaSummary: String {
        guard media.isSignedIn else { return "Seerr is not connected" }
        guard !media.requestSummaryRequests.isEmpty else { return "No requests yet" }
        return "\(media.requestSummaryRequests.count) requests"
    }

    private var mediaDetail: String {
        guard media.isSignedIn else { return "Sign in to search and request media" }
        guard !media.requestSummaryRequests.isEmpty else { return "Search Seerr to find something to watch" }
        let readyCount = media.requestSummaryRequests.filter {
            $0.media?.status == SeerrMediaAvailability.available.rawValue || $0.status == 5
        }.count
        let processingCount = activeMediaRequests.filter { request in
            let availability = request.media?.status.flatMap { SeerrMediaAvailability(rawValue: $0) }
            return availability == .queued || availability == .downloading || availability == .partlyAvailable
                || request.status == 2 && availability != .available
        }.count
        let pendingCount = activeMediaRequests.filter { $0.status == 1 }.count
        let issueCount = media.requestSummaryRequests.filter {
            $0.status == 3 || $0.status == 4
                || $0.media?.status == SeerrMediaAvailability.blocklisted.rawValue
                || $0.media?.status == SeerrMediaAvailability.deleted.rawValue
        }.count
        return [
            pendingCount > 0 ? "\(pendingCount) pending" : nil,
            processingCount > 0 ? "\(processingCount) processing" : nil,
            readyCount > 0 ? "\(readyCount) ready" : nil,
            issueCount > 0 ? "\(issueCount) need attention" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) { SectionHeader(title); content() }
    }
}

/// One workflow: what it is doing now, what it has been doing, and the button
/// that starts or stops it.
struct WorkflowCard: View {
    let row: RunRow

    @Environment(AppState.self) private var state
    @Environment(\.palette) private var palette

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Link(destination: row.run?.url ?? state.repository.actionsURL) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        StatusDot(
                            colour: palette.color(for: row.status),
                            size: 8,
                            isPulsing: row.status.isActive
                        )
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.workflow.displayName)
                                .font(Typeface.headline)
                                .foregroundStyle(palette.textPrimary)
                            Text(row.workflow.summary)
                                .font(Typeface.caption)
                                .foregroundStyle(palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "arrow.up.right")
                            .font(Typeface.footnote.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        status
                        Spacer(minLength: 0)
                        control
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        status
                        control
                    }
                }
            }
        }
    }

    private var status: some View {
        Text(row.subtitle())
            .font(Typeface.footnote)
            .foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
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
                Label("Run", systemImage: "play.fill")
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
            .frame(width: 36, height: 36)
            .background(
                reduceTransparency ? AnyShapeStyle(palette.surfaceRaised) : AnyShapeStyle(.ultraThinMaterial),
                in: Circle()
            )
            .overlay {
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.62), palette.border.opacity(0.65), palette.border.opacity(0.35)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: Metrics.hairline
                    )
            }
            .shadow(color: .black.opacity(0.1), radius: 7, x: 0, y: 3)
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Profile and app settings")
    }

}
