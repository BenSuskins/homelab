import HomelabCore
import SwiftUI

/// Workflows, their runs and the pull requests that start them. The server decides what can
/// start, cancel or merge, and what each button asks for first.
struct DeploymentsView: View {
    /// Restarts the refresh loop when the app comes back and after every action.
    private struct Following: Equatable {
        let isActive: Bool
        let revision: Int
    }

    @Environment(Session.self) private var session
    @Environment(\.scenePhase) private var scenePhase
    @State private var isShowingProfile = false

    private var deployments: DeploymentScreens { session.deploymentScreens }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let failure = deployments.failure {
                    RequestFailure(message: screenMessage(failure)) { await deployments.refresh() }
                    if deployments.page != nil { OffTailnetNotice(detail: "Showing the last successful read") }
                }
                RefusalNotice(deployments: deployments)
                if let page = deployments.page {
                    sections(page)
                } else if deployments.failure == nil || deployments.isRefreshing {
                    VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                        SectionHeader("Workflows")
                        ForEach(0..<4, id: \.self) { _ in Card { SkeletonActionRow() } }
                    }
                    .skeleton("Loading deployments")
                }
            }
            .screenMargins()
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .pinnedHeader {
            ScreenHeader(title: "Deployments", profileAction: { isShowingProfile = true })
        }
        .refreshable { await deployments.refresh() }
        .task(id: Following(isActive: scenePhase == .active, revision: deployments.revision)) {
            guard scenePhase == .active else { return }
            await deployments.follow()
        }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }

    @ViewBuilder private func sections(_ page: DeploymentsPage) -> some View {
        if session.displays("github.workflows") {
            section(page.workflows.heading, summary: page.workflows.summary) {
                ForEach(page.workflows.rows.prefix(limit("github.workflows"))) { WorkflowCard(row: $0) }
            }
        }
        // Only shown when the layout says how many.
        if let limit = session.options("github.run_history")?.limit {
            RunTimeline(runs: Array(page.runs.prefix(limit)))
        }
        if session.displays("github.pull_requests") {
            section(page.pulls.heading, summary: page.pulls.summary) {
                ForEach(page.pulls.rows.prefix(limit("github.pull_requests"))) { PullRequestCard(row: $0) }
                if page.pulls.rows.isEmpty, let empty = page.pulls.empty {
                    EmptyState(title: empty.title, message: empty.message, symbol: empty.symbol)
                }
            }
        }
    }

    private func limit(_ view: String) -> Int { session.options(view)?.limit ?? .max }

    private func section<Content: View>(
        _ heading: String, summary: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionSummary(heading: heading, summary: summary, isRefreshing: deployments.isRefreshing)
            content()
        }
    }
}

private struct SectionSummary: View {
    let heading, summary: String
    let isRefreshing: Bool

    @Environment(\.palette) private var palette

    var body: some View {
        SectionHeader(heading) {
            if isRefreshing {
                ProgressView().controlSize(.mini).tint(palette.textTertiary)
            } else {
                Text(summary)
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textTertiary)
            }
        }
    }
}

/// Why the last action did not work, until someone has read it.
private struct RefusalNotice: View {
    let deployments: DeploymentScreens

    @Environment(\.palette) private var palette

    var body: some View {
        if let refusal = deployments.refusal {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(screenMessage(refusal), systemImage: "exclamationmark.triangle")
                    .font(Typeface.caption)
                    .foregroundStyle(palette.negative)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Dismiss") { deployments.dismissRefusal() }
                    .font(Typeface.caption)
                    .frame(minHeight: Metrics.touchTarget)
            }
        }
    }
}

/// A button that the server describes, or a spinner while the server works on it.
private struct DeploymentButton: View {
    let action: ScreenAction

    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette

    var body: some View {
        if session.deploymentScreens.isBusy(action) {
            ProgressView()
                .controlSize(.small)
                .tint(palette.textSecondary)
                .frame(width: Metrics.touchTarget, height: Metrics.touchTarget)
        } else if action.isDestructive {
            IconButton(symbol: action.symbol ?? "xmark", label: action.spokenLabel, tint: palette.negative, action: perform)
        } else {
            Button(action: perform) {
                Label(action.label, systemImage: action.symbol ?? "play.fill").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.homelabCompact)
            .disabled(action.isDisabled)
            .accessibilityLabel(action.spokenLabel)
        }
    }

    private func perform() {
        Task { await session.deploymentScreens.perform(action) }
    }
}

/// One workflow: what it is doing now, and the button that starts or stops it.
private struct WorkflowCard: View {
    let row: DeploymentsPage.Workflow

    @Environment(\.palette) private var palette

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Link(destination: row.url) {
                    HStack(alignment: .firstTextBaseline, spacing: Metrics.rowSpacing) {
                        StatusDot(colour: palette.color(forTone: row.tone), isPulsing: row.active)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.title)
                                .font(Typeface.headline)
                                .foregroundStyle(palette.textPrimary)
                            Text(row.detail)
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
        Text(row.status)
            .font(Typeface.footnote)
            .foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var control: some View {
        if let action = row.action { DeploymentButton(action: action) }
    }
}

/// The last few runs of every workflow, newest first.
private struct RunTimeline: View {
    let runs: [DeploymentsPage.Run]

    @Environment(\.palette) private var palette

    var body: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(runs) { run in
                    if run.id != runs.first?.id {
                        RowDivider(leading: Metrics.textInset(after: 8))
                    }
                    Link(destination: run.url) { label(run) }
                }
            }
        }
    }

    private func label(_ run: DeploymentsPage.Run) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.rowSpacing) {
            StatusDot(colour: palette.color(forTone: run.tone))
            VStack(alignment: .leading, spacing: 4) {
                Text(run.title)
                    .font(Typeface.headline)
                    .foregroundStyle(palette.textPrimary)
                Text(run.detail)
                    .font(Typeface.footnote.monospacedDigit())
                    .foregroundStyle(palette.textSecondary)
            }
            Spacer(minLength: 8)
            if let age = run.age {
                Text(age)
                    .font(Typeface.footnote.monospacedDigit())
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, Metrics.rowPadding)
        .frame(minHeight: Metrics.touchTarget)
    }
}

/// A visible button and not a swipe, because merging deploys.
private struct PullRequestCard: View {
    let row: DeploymentsPage.Pull

    @Environment(\.palette) private var palette

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                NavigationLink {
                    PullRequestDetailScreen(row: row)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Metrics.rowSpacing) {
                        Image(systemName: row.symbol)
                            .foregroundStyle(tint)
                            .accessibilityHidden(true)
                        Text(row.title)
                            .font(Typeface.headline)
                            .foregroundStyle(palette.textPrimary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        RowAccessory()
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        metadata
                        Spacer(minLength: 0)
                        control
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        metadata
                        control
                    }
                }
            }
        }
    }

    private var tint: Color { palette.color(forTone: row.status.tone) }

    private var metadata: some View {
        Text(row.detail)
            .font(Typeface.footnote)
            .foregroundStyle(palette.textSecondary)
    }

    @ViewBuilder private var control: some View {
        if let action = row.action {
            DeploymentButton(action: action)
        } else {
            Pill(text: row.status.label, tint: tint)
        }
    }
}

private struct PullRequestDetailScreen: View {
    let row: DeploymentsPage.Pull

    @Environment(Session.self) private var session
    @Environment(\.palette) private var palette
    @State private var page: PullPage?
    @State private var failure: String?
    @State private var isShowingProfile = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let page {
                    heading(page)
                    RefusalNotice(deployments: session.deploymentScreens)
                    RowDivider()
                    if page.body.isEmpty {
                        Text(page.empty).foregroundStyle(palette.textSecondary)
                    } else {
                        DescriptionMarkdown(source: page.body, baseURL: page.link.url)
                    }
                } else if failure == nil {
                    VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                        SkeletonActionRow()
                        SkeletonParagraph()
                        SkeletonParagraph()
                    }
                    .skeleton("Loading pull request")
                }
                if let failure {
                    RequestFailure(message: failure) { await load() }
                }
            }
            .textSelection(.enabled)
            .screenMargins()
        }
        .pushedScreen(row.name, profileAction: { isShowingProfile = true })
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
        // Merging here or on the list changes this page too.
        .task(id: session.deploymentScreens.revision) { await load() }
    }

    @ViewBuilder private func heading(_ page: PullPage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(page.title).font(.title2.weight(.semibold))
            Text(page.detail).font(Typeface.caption).foregroundStyle(palette.textSecondary)
            Text(page.target).font(Typeface.caption).foregroundStyle(palette.textSecondary)
        }
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            Text(page.status).font(Typeface.headline)
            if let note = page.note {
                Text(note).font(Typeface.caption).foregroundStyle(palette.textSecondary)
            }
            if let action = page.action {
                let isBusy = session.deploymentScreens.isBusy(action)
                Button {
                    Task { await session.deploymentScreens.perform(action) }
                } label: {
                    if isBusy { ProgressView() } else { Text(action.label) }
                }
                .buttonStyle(.homelabProminent)
                .disabled(isBusy || action.isDisabled)
                .accessibilityLabel(action.spokenLabel)
            }
            Link(destination: page.link.url) { Label(page.link.label, systemImage: page.link.symbol) }
                .frame(minHeight: Metrics.touchTarget)
        }
    }

    private func load() async {
        do {
            if let latest = try await session.deploymentScreens.pull(row.path) { page = latest }
            failure = nil
        } catch {
            // Leaving the screen cancels the request.
            if !Task.isCancelled { failure = screenMessage(error) }
        }
    }
}
