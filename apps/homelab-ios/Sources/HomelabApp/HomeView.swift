import HomelabCore
import SwiftUI

/// A compact command-centre overview with direct paths to operational detail.
struct HomeView: View {
    @Environment(Session.self) private var session
    @Environment(AppNavigation.self) private var navigation
    @Environment(MediaStore.self) private var media
    @Environment(HomeEventFeed.self) private var events
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var scenePhase

    @State private var isShowingProfile = false

    private var home: HomeScreens { session.homeScreens }

    var body: some View {
        ScrollView {
            // Feed rows are direct children, so that only the ones in view are built.
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                    if displaysSummary { summary }
                    if !tiles.isEmpty || showsMediaTile { tileGrid }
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
            async let summary: Void = home.refresh()
            async let requests: Void = refreshRequests()
            async let feed: Void = refreshEvents()
            _ = await (summary, requests, feed)
        }
        // Also runs when a refreshed manifest first offers the feed to an installed app.
        .task(id: scenePhase == .active && displaysEvents) {
            guard scenePhase == .active else { return }
            await refreshEvents()
        }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }

    private func refreshEvents() async {
        guard displaysEvents else { return }
        await events.refresh()
    }

    private func refreshRequests() async {
        guard session.displays("media.my_requests") else { return }
        await media.refreshRequests()
    }

    // MARK: Summary

    private var displaysSummary: Bool { session.displays("homelab.summary") }

    private var tiles: [ScreenTile] { displaysSummary ? home.page?.tiles ?? [] : [] }

    @ViewBuilder private var summary: some View {
        if let failure = home.failure {
            RequestFailure(message: screenMessage(failure)) { await home.refresh() }
            if home.page != nil { OffTailnetNotice(detail: "Showing the last successful reading") }
        }
        if let page = home.page {
            if let attention = page.attention {
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    SectionHeader(attention.heading)
                    ForEach(attention.rows) { AlertCard(alert: $0) }
                }
            }
            overview(page)
        } else if home.isRefreshing {
            LoadingRow("Loading homelab…")
        }
    }

    private func overview(_ page: HomePage) -> some View {
        // An old answer must not look like good news.
        let tone = home.failure == nil ? page.overview.tone : ""
        return Card {
            HStack(spacing: Metrics.rowSpacing) {
                DashboardIcon(symbol: "waveform.path.ecg", tint: palette.color(forTone: tone))
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.overview.title)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    ForEach(page.overview.notes, id: \.self) { note in
                        Text(note)
                            .font(Typeface.caption)
                            .foregroundStyle(palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text("Updated \(RelativeTime.ago(page.updatedAt, now: context.date))")
                            .font(Typeface.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                Spacer(minLength: 0)
                if home.isRefreshing { ProgressView().controlSize(.mini) }
            }
            .frame(minHeight: 44)
        }
    }

    private var tileGrid: some View {
        let column = GridItem(.flexible(), spacing: Metrics.cardSpacing)
        let columns = Array(repeating: column, count: textSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: Metrics.cardSpacing) {
            ForEach(tiles) { tile in
                Button { if let place = tile.opens { navigation.open(place) } } label: {
                    DashboardTile(tile, palette: palette)
                }
                .buttonStyle(.plain)
            }
            if showsMediaTile { mediaTile }
        }
    }

    private var displaysEvents: Bool { session.displays("homelab.events") }

    @ViewBuilder private var eventRows: some View {
        eventHeader
            .padding(.top, displaysSummary || showsMediaTile ? Metrics.sectionSpacing : 0)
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
        guard session.displays("media.my_requests") else { return false }
        let hidesWhenEmpty = session.options("media.my_requests")?.hide_when_empty == true
        return !hidesWhenEmpty || media.requests?.summary.empty != true
    }

    /// The sign-in to media lives on this phone, so the phone says how that is.
    private var mediaTile: some View {
        Button {
            if media.isSignedIn { navigation.openMediaRequests() } else { navigation.selectedTab = .media }
        } label: {
            DashboardTile(
                title: "Media requests", value: media.requests?.summary.count ?? "—", symbol: "list.bullet",
                tint: palette.mediaRequests, detail: mediaDetail
            )
        }
        .buttonStyle(.plain)
    }

    private var mediaDetail: String {
        if media.isRestoring { return "Checking sign-in" }
        guard media.isSignedIn else { return "Not connected" }
        guard let requests = media.requests else {
            return media.requestsFailure == nil ? "Loading…" : "Unavailable"
        }
        if media.requestsFailure != nil { return "Last known" }
        return requests.summary.headline
    }
}

/// One thing that needs attention, with a way to the screen that helps.
private struct AlertCard: View {
    let alert: HomePage.Alert

    @Environment(AppNavigation.self) private var navigation
    @Environment(\.palette) private var palette

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: 12) {
                DashboardIcon(symbol: "exclamationmark.triangle.fill", tint: palette.color(forTone: alert.tone))
                VStack(alignment: .leading, spacing: 4) {
                    Text(alert.title).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                    Text(alert.detail)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(alert.button) { navigation.open(alert.opens) }.buttonStyle(.homelabCompact)
            }
            .frame(minHeight: 44)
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
