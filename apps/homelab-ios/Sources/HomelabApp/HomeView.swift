import HomelabCore
import SwiftUI

/// A compact command-centre overview with direct paths to operational detail.
struct HomeView: View {
    @Environment(AppState.self) private var state
    @Environment(Session.self) private var session
    @Environment(AppNavigation.self) private var navigation
    @Environment(MediaStore.self) private var media
    @Environment(ActivityMonitor.self) private var activity
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var scenePhase

    @State private var isShowingProfile = false

    private var health: HealthMonitor { session.healthMonitor }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if session.displays("prometheus.summary") || displaysActivity {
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
                if displaysActivity { activitySection }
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
            async let requests: Void = refreshRequests()
            async let feed: Void = refreshActivity()
            _ = await (status, healthRefresh, requests, feed)
        }
        .task(id: activityTrigger) {
            guard scenePhase == .active, !media.isRestoring else { return }
            // Runs and requests settle moments apart at launch. One read covers both.
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            await refreshActivity()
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

    private func refreshActivity() async {
        guard displaysActivity else { return }
        await activity.reload()
    }

    private func refreshRequests() async {
        guard session.displays("seerr.my_requests") else { return }
        await media.refreshRequests(all: false)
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
                    "Pull requests", value: runs == .unknown ? "—" : "\(state.snapshot.pullRequests.count)",
                    detail: runs == .current ? "\(state.mergeablePullRequests.count) ready" : fallback,
                    symbol: "arrow.trianglehead.pull", tint: .pink
                ) { navigation.openDeployments() }
            }
            if showsMediaTile { mediaTile }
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

    private var displaysActivity: Bool {
        session.displays("github.activity") || session.displays("seerr.my_requests")
    }

    private var activitySection: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader("Recent activity") {
                    if activity.failureMessage != nil, let refreshed = activity.lastRefreshedAt {
                        Text("Updated \(RelativeTime.ago(refreshed, now: context.date))")
                            .font(Typeface.footnote)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                if let message = activity.failureMessage {
                    RequestFailure(message: message) { await activity.refresh() }
                }
                if !activity.entries.isEmpty {
                    ActivityFeedCard(entries: activity.entries, now: context.date)
                } else if activity.failureMessage == nil {
                    if activity.lastRefreshedAt == nil {
                        ProgressView("Loading recent activity…")
                    } else {
                        EmptyState(title: "No recent activity", message: "Workflow runs and your media requests appear here.")
                    }
                }
            }
        }
    }

    /// Whatever could put a new row in the feed, or change one already there.
    private struct ActivityTrigger: Equatable {
        let isActive: Bool
        let isRestoringMedia: Bool
        let isSignedInToMedia: Bool
        let runs: [String]
        let requests: [String]
    }

    private var activityTrigger: ActivityTrigger {
        ActivityTrigger(
            isActive: scenePhase == .active,
            isRestoringMedia: media.isRestoring,
            isSignedInToMedia: media.isSignedIn,
            runs: state.snapshot.runRows.map { "\($0.run?.identifier ?? 0) \($0.status.rawValue)" },
            requests: media.requestSummaryRequests?.map { "\($0.id) \($0.badge?.label ?? "")" } ?? []
        )
    }

    private var showsMediaTile: Bool {
        guard session.displays("seerr.my_requests") else { return false }
        let hidesWhenEmpty = session.options("seerr.my_requests")?.hide_when_empty == true
        return !hidesWhenEmpty || media.requestSummaryRequests?.isEmpty != true
    }

    private var mediaTile: some View {
        summaryTile(
            "Media requests", value: media.requestSummaryRequests.map { "\($0.count)" } ?? "—",
            detail: mediaDetail, symbol: "play.rectangle.on.rectangle", tint: .orange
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
        return requests.isEmpty ? "None yet" : media.requestSummary ?? ""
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

/// Everything recent from every source, newest first. Rows are read-only.
private struct ActivityFeedCard: View {
    let entries: [ActivityEntry]
    let now: Date

    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    if entry.id != entries.first?.id {
                        Rectangle()
                            .fill(palette.border)
                            .frame(height: Metrics.hairline)
                    }
                    row(entry)
                }
            }
        }
    }

    private func row(_ entry: ActivityEntry) -> some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            DashboardIcon(symbol: symbol(for: entry.source), tint: entry.status.tint(palette))
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(Typeface.body)
                    .foregroundStyle(palette.textPrimary)
                if let detail = entry.detail {
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
                ComponentPill(component: entry.status)
                Text(RelativeTime.ago(entry.time, now: now))
                    .font(Typeface.footnote.monospacedDigit())
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func symbol(for source: String) -> String {
        switch source {
        case ActivitySourceID.workflows: "arrow.triangle.2.circlepath"
        case ActivitySourceID.mediaRequests: "play.rectangle.on.rectangle"
        default: "clock.arrow.circlepath"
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
