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
                if session.displays("prometheus.summary") || session.displays("github.activity") {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        let status = LabOverview(health: health.snapshot, workflows: state.snapshot,
                                                 healthFailed: health.failure != nil, now: context.date)
                        let fresh = ReadingFreshness(updated: health.snapshot.lastRefreshedAt,
                                                     failed: health.failure != nil, now: context.date)
                        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                            if session.displays("prometheus.summary"), session.displays("github.activity") {
                                attention(status)
                                overview(status, freshness: fresh)
                            }
                            summaryGrid(stale: fresh == .stale, runs: state.snapshot.freshness(at: context.date))
                        }
                    }
                }
                if session.displays("github.activity") {
                    VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                        SectionHeader("Workflow activity") {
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
                        if let limit = session.options("github.activity")?.limit, !state.history.timeline.isEmpty {
                            ActivityTimeline(entries: Array(state.history.timeline.prefix(limit)))
                        } else if let row = state.snapshot.featuredWorkflow {
                            latestWorkflow(row)
                        } else if state.snapshot.lastRefreshedAt != nil && state.snapshot.errorMessage == nil {
                            Text("No workflow runs yet")
                                .font(Typeface.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                }
                if session.displays("seerr.my_requests"),
                   session.options("seerr.my_requests")?.hide_when_empty != true || media.requestSummaryRequests?.isEmpty != true {
                    mediaPreview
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
        .task {
            guard session.displays("prometheus.summary") else { return }
            await health.refresh()
            if let seconds = session.options("prometheus.summary")?.refresh_interval {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                    await health.refresh()
                }
            }
        }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }

    private func summaryGrid(stale: Bool, runs: ReadingFreshness) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: textSize.isAccessibilitySize ? 1 : 2)
        let fallback = runs == .unknown ? "Unavailable" : "Last known"
        return LazyVGrid(columns: columns, spacing: 12) {
            if session.displays("prometheus.summary") {
                summaryTile(
                    "Hosts", value: "\(health.snapshot.reportingCount)/\(health.snapshot.hosts.count)",
                    detail: stale ? "Last known" : health.snapshot.hostDetail,
                    symbol: "server.rack", tint: palette.accent
                ) { navigation.openHealth() }
                summaryTile(
                    "Services", value: health.snapshot.serviceCountLabel,
                    detail: serviceDetail(stale: stale),
                    symbol: "square.stack.3d.up", tint: palette.inProgress
                ) { navigation.openHealth() }
            }
            if session.displays("github.activity") {
                summaryTile(
                    "Workflows", value: runs == .unknown ? "—" : "\(state.snapshot.runRows.count)",
                    detail: runs == .current ? "\(state.snapshot.runRows.filter { $0.status.isActive }.count) active" : fallback,
                    symbol: "arrow.triangle.2.circlepath", tint: .orange
                ) { navigation.openDeployments() }
                summaryTile(
                    "Pull requests", value: runs == .unknown ? "—" : "\(state.snapshot.pullRequests.count)",
                    detail: runs == .current ? "\(state.mergeablePullRequests.count) ready" : fallback,
                    symbol: "arrow.trianglehead.pull", tint: .pink
                ) { navigation.openDeployments() }
            }
        }
    }

    private func serviceDetail(stale: Bool) -> String {
        if stale { return "Last known" }
        if health.snapshot.services.isEmpty { return "Unavailable" }
        let downCount = health.snapshot.downCount
        return downCount == 0 ? "All up" : "\(downCount) need attention"
    }

    private func overview(_ status: LabOverview, freshness: ReadingFreshness) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    DashboardIcon(symbol: "waveform.path.ecg", tint: palette.color(for: status))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(status == .unknown && health.isRefreshing ? "Loading homelab…" : status.title)
                            .font(Typeface.headline)
                            .foregroundStyle(palette.textPrimary)
                        if let refreshed = health.snapshot.lastRefreshedAt {
                            Text(freshness == .stale ? "Last health reading \(RelativeTime.ago(refreshed))" : "Updated \(RelativeTime.ago(refreshed))")
                                .font(Typeface.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if state.isRefreshing || health.isRefreshing { ProgressView().controlSize(.mini) }
                }
                .frame(minHeight: 44)
                if let failure = health.failure {
                    RequestFailure(message: failure.displayMessage) { await health.refresh() }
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

    @ViewBuilder private func attention(_ status: LabOverview) -> some View {
        switch status {
        case .service(let service, _):
            section("Needs attention") {
                attentionCard(status.headline, detail: service.host, button: "Logs") {
                    navigation.openHealth(.logs(service.host))
                }
            }
        case .host:
            section("Needs attention") {
                ForEach(health.snapshot.strainedHosts) { host in
                    attentionCard(host.host, detail: host.pressureDetail, button: "Details", tint: palette.color(for: host.severity)) {
                        navigation.openHealth(.host(host.host))
                    }
                }
            }
        case .workflow(let row):
            section("Needs attention") {
                attentionCard(status.headline, detail: row.subtitle(), button: "Open") {
                    navigation.openDeployments()
                }
            }
        case .unknown, .stale, .missingHosts, .missingServices, .missingWorkflows, .healthy:
            EmptyView()
        }
    }

    private func attentionCard(_ title: String, detail: String, button: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Card {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(tint ?? palette.warning)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Typeface.body).foregroundStyle(palette.textPrimary)
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(button, action: action).font(Typeface.caption.weight(.semibold))
            }
            .frame(minHeight: 44)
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

    private var mediaSummary: String {
        if media.isRestoring { return "Restoring media session…" }
        guard media.isSignedIn else { return "Seerr is not connected" }
        guard let requests = media.requestSummaryRequests else {
            return media.isLoadingRequests ? "Loading requests…" : "Requests unavailable"
        }
        if requests.isEmpty { return "No requests yet" }
        let count = min(requests.count, session.options("seerr.my_requests")?.limit ?? requests.count)
        return count == 1 ? "1 recent request" : "\(count) recent requests"
    }

    private var mediaDetail: String {
        if media.isRestoring { return "Checking saved sign-in" }
        guard media.isSignedIn else { return "Sign in to search and request media" }
        guard let requests = media.requestSummaryRequests else { return "Open Media to view requests" }
        guard !requests.isEmpty else { return "Search Seerr to find something to watch" }
        return media.homeSummary ?? ""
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
                        if state.canWrite { control }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        status
                        if state.canWrite { control }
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
struct ActivityTimeline: View {
    @Environment(Session.self) private var session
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

            if session.options("github.activity")?.show_duration != false, let duration = entry.run.duration(now: Date()), !entry.run.status.isOpen {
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
