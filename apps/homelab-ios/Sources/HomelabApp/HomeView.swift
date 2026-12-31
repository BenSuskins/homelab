import HomelabCore
import SwiftUI

/// A compact command-centre overview with direct paths to operational detail.
struct HomeView: View {
    @Environment(AppState.self) private var state
    @Environment(Session.self) private var session
    @Environment(AppNavigation.self) private var navigation
    @Environment(MediaStore.self) private var media
    @Environment(HomeEventFeed.self) private var events
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var scenePhase

    @State private var isShowingProfile = false

    private var health: HealthMonitor { session.healthMonitor }

    var body: some View {
        ScrollView {
            // Feed rows are direct children, so that only the ones in view are built.
            LazyVStack(alignment: .leading, spacing: 0) {
                if displaysSummary {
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
                if displaysEvents { eventRows }
            }
            .screenMargins()
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .pinnedHeader {
            ScreenHeader(title: "Home", profileAction: { isShowingProfile = true })
        }
        .refreshable {
            state.invalidateHistory()
            async let status: Void = state.refresh()
            async let healthRefresh: Void = health.refresh()
            async let requests: Void = refreshRequests()
            async let feed: Void = refreshEvents()
            _ = await (status, healthRefresh, requests, feed)
        }
        // Also runs when a refreshed manifest first offers the feed to an installed app.
        .task(id: scenePhase == .active && displaysEvents) {
            guard scenePhase == .active else { return }
            await refreshEvents()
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

    private func refreshEvents() async {
        guard displaysEvents else { return }
        await events.refresh()
    }

    private func refreshRequests() async {
        guard session.displays("seerr.my_requests") else { return }
        await media.refreshRequests(all: false)
    }

    private func summaryGrid(stale: Bool, runs: ReadingFreshness) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: Metrics.cardSpacing), count: textSize.isAccessibilitySize ? 1 : 2)
        let fallback = runs == .unknown ? "Unavailable" : "Last known"
        return LazyVGrid(columns: columns, spacing: Metrics.cardSpacing) {
            if session.displays("prometheus.summary") {
                summaryTile(
                    "Hosts", value: "\(health.snapshot.reportingCount)/\(health.snapshot.hosts.count)",
                    detail: stale ? "Last known" : health.snapshot.hostDetail,
                    symbol: "server.rack", tint: palette.hosts, alert: hostsAlert
                ) { navigation.openHealth() }
                summaryTile(
                    "Services", value: health.snapshot.serviceCountLabel,
                    detail: serviceDetail(stale: stale),
                    symbol: "square.stack.3d.up",
                    tint: palette.services, alert: health.snapshot.downCount > 0 ? palette.negative : nil
                ) { navigation.openHealth() }
            }
            if session.displays("github.activity") {
                summaryTile(
                    "Pull requests", value: runs == .unknown ? "—" : "\(state.snapshot.pullRequests.count)",
                    detail: runs == .current ? "\(state.mergeablePullRequests.count) ready" : fallback,
                    symbol: "arrow.trianglehead.pull", tint: palette.pullRequests
                ) { navigation.openDeployments() }
            }
            if showsMediaTile { mediaTile }
        }
    }

    private var hostsAlert: Color? {
        let snapshot = health.snapshot
        if snapshot.strainedHosts.contains(where: { $0.severity == .critical }) { return palette.negative }
        let needsAttention = !snapshot.strainedHosts.isEmpty || snapshot.reportingCount < snapshot.hosts.count
        return needsAttention ? palette.warning : nil
    }

    private func serviceDetail(stale: Bool) -> String {
        if stale { return "Last known" }
        if health.snapshot.services.isEmpty { return "Unavailable" }
        let downCount = health.snapshot.downCount
        return downCount == 0 ? "All up" : "\(downCount) need attention"
    }

    private func overview(_ status: LabOverview, freshness: ReadingFreshness) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                HStack(spacing: Metrics.rowSpacing) {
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
                    RequestFailure(message: failure.displayMessage, isInsideCard: true) { await health.refresh() }
                }
                if let error = state.snapshot.errorMessage, state.actionFailure == nil {
                    RequestFailure(message: error, isInsideCard: true) { await state.refresh() }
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
                DashboardIcon(symbol: "exclamationmark.triangle.fill", tint: tint ?? palette.warning)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(button, action: action).buttonStyle(.homelabCompact)
            }
            .frame(minHeight: 44)
        }
    }

    private func summaryTile(
        _ title: String, value: String, detail: String, symbol: String, tint: Color,
        alert: Color? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            DashboardTile(title: title, value: value, symbol: symbol, tint: tint, alert: alert, detail: detail)
        }
        .buttonStyle(.plain)
    }

    private var displaysSummary: Bool {
        session.displays("prometheus.summary") || session.displays("github.activity")
            || session.displays("seerr.my_requests")
    }

    private var displaysEvents: Bool { session.displays("homelab.events") }

    @ViewBuilder private var eventRows: some View {
        eventHeader
            .padding(.top, displaysSummary ? Metrics.sectionSpacing : 0)
            .padding(.bottom, Metrics.cardSpacing)
        if events.refreshFailed {
            RequestFailure(message: "Could not load recent activity.") { await events.refresh() }
                .padding(.bottom, Metrics.cardSpacing)
        }
        ForEach(events.events) { event in
            HomeEventRow(event: event, isFirst: event.id == events.events.first?.id,
                         isLast: event.id == events.events.last?.id)
        }
        if events.events.isEmpty {
            if events.lastRefreshedAt != nil {
                EmptyState(title: "No activity yet", message: "Deployments and media requests appear here as they happen.")
            } else if !events.refreshFailed {
                LoadingRow("Loading recent activity…")
            }
        } else if events.olderFailed {
            RequestFailure(message: "Could not load older activity.") { await events.loadOlder() }
                .padding(.top, Metrics.cardSpacing)
        } else if events.hasOlder {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel("Loading older activity")
                // The count starts another load if this is still in view after one.
                .task(id: events.events.count) { await events.loadOlder() }
        }
    }

    private var eventHeader: some View {
        SectionHeader("Recent activity") {
            if events.refreshFailed, let refreshed = events.lastRefreshedAt {
                Text("Updated \(RelativeTime.ago(refreshed))")
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textSecondary)
            }
        }
    }

    private var showsMediaTile: Bool {
        guard session.displays("seerr.my_requests") else { return false }
        let hidesWhenEmpty = session.options("seerr.my_requests")?.hide_when_empty == true
        return !hidesWhenEmpty || media.requestSummaryRequests?.isEmpty != true
    }

    private var mediaTile: some View {
        summaryTile(
            "Media requests", value: media.requestCount ?? "—",
            detail: mediaDetail, symbol: "list.bullet", tint: palette.mediaRequests
        ) {
            if media.isSignedIn { navigation.openMediaRequests() }
            else { navigation.selectedTab = .media }
        }
    }

    private var mediaDetail: String {
        if media.isRestoring { return "Checking sign-in" }
        guard media.isSignedIn else { return "Not connected" }
        guard let requests = media.requestSummaryRequests else {
            return media.requestsFailure == nil ? "Loading…" : "Unavailable"
        }
        if media.requestsFailure != nil { return "Last known" }
        return requests.isEmpty ? "None yet" : media.requestHeadline ?? ""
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
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Link(destination: row.run?.url ?? state.repository.actionsURL) {
                    HStack(alignment: .firstTextBaseline, spacing: Metrics.rowSpacing) {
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
                        RowAccessory(destination: .external)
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
                .frame(width: Metrics.touchTarget, height: Metrics.touchTarget)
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
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.homelabCompact)
            .disabled(!state.canTrigger(row.workflow))
            .accessibilityLabel("Run \(row.workflow.displayName). \(row.workflow.summary). Face ID required.")
        }
    }
}

/// One read-only line of the feed. The first and last round off the shared card.
private struct HomeEventRow: View {
    let event: HomeEvent
    let isFirst: Bool
    let isLast: Bool

    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            DashboardIcon(symbol: event.symbol, tint: event.status.tint(palette))
            VStack(alignment: .leading, spacing: 4) {
                Text(event.title)
                    .font(Typeface.headline)
                    .foregroundStyle(palette.textPrimary)
                if let detail = event.detail {
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
                ComponentPill(component: event.status)
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(RelativeTime.ago(event.time, now: context.date))
                        .font(Typeface.footnote.monospacedDigit())
                        .foregroundStyle(palette.textSecondary)
                }
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, Metrics.rowPadding)
        .frame(maxWidth: .infinity, minHeight: Metrics.touchTarget, alignment: .leading)
        .background(shape.fill(palette.surface))
        .overlay(alignment: .top) {
            if !isFirst {
                RowDivider(leading: textSize.isAccessibilitySize
                    ? Metrics.cardPadding : Metrics.textInset(after: Metrics.iconBadge))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var shape: UnevenRoundedRectangle {
        let top = isFirst ? Metrics.corner : 0
        let bottom = isLast ? Metrics.corner : 0
        return UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous
        )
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
                        RowDivider(leading: Metrics.textInset(after: 8))
                    }
                    row(entries[index])
                }
            }
        }
    }

    private func row(_ entry: ActivityHistory.TimelineEntry) -> some View {
        Link(destination: entry.run.url) {
            HStack(alignment: .firstTextBaseline, spacing: Metrics.rowSpacing) {
                StatusDot(colour: palette.color(for: entry.run.status))
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.workflow.displayName)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    Text(outcome(of: entry.run))
                        .font(Typeface.footnote.monospacedDigit())
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer(minLength: 8)
                if let started = entry.run.startedAt {
                    Text(RelativeTime.ago(started))
                        .font(Typeface.footnote.monospacedDigit())
                        .foregroundStyle(palette.textSecondary)
                }
            }
            .padding(.horizontal, Metrics.cardPadding)
            .padding(.vertical, Metrics.rowPadding)
            .frame(minHeight: Metrics.touchTarget)
        }
    }

    private func outcome(of run: WorkflowRunSummary) -> String {
        let label = RunStatusPresentation(run.status).label
        guard session.options("github.activity")?.show_duration != false, !run.status.isOpen,
              let duration = run.duration(now: Date()) else { return label }
        return "\(label) · \(RelativeTime.duration(duration))"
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
