import HomelabCore
import SwiftUI

struct DeploymentsView: View {
    @Environment(AppState.self) private var state
    @Environment(\.palette) private var palette
    @State private var isShowingProfile = false
    @State private var isPullRefreshing = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    SectionHeader("Workflows") {
                        Text("\(state.snapshot.runRows.count) available")
                            .font(Typeface.footnote)
                            .foregroundStyle(palette.textTertiary)
                    }
                    Card(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(state.snapshot.runRows.enumerated()), id: \.element.id) { index, row in
                                if index > 0 { Divider().overlay(palette.border) }
                                WorkflowCard(row: row)
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    SectionHeader("Pull requests") {
                        Text("\(state.snapshot.pullRequests.count) open · \(state.mergeablePullRequests.count) ready")
                            .font(Typeface.footnote)
                            .foregroundStyle(palette.textTertiary)
                    }
                    PullRequestsView(embedded: true)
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
            VStack(spacing: 0) {
                ScreenHeader(title: "Deployments", profileAction: { isShowingProfile = true })
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.top, 2)
                    .padding(.bottom, 8)
                if isPullRefreshing {
                    ProgressView("Refreshing deployments…")
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.textSecondary)
                        .tint(palette.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .accessibilityElement(children: .combine)
                }
            }
            .background(palette.canvas)
        }
        .refreshable {
            isPullRefreshing = true
            defer { isPullRefreshing = false }
            state.invalidateHistory()
            await state.refresh()
        }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }
}

/// Open pull requests, with the one that can be merged made obvious and the
/// consequence of merging said out loud: a squash onto `main` starts Update
/// Homelab, which deploys six hosts.
struct PullRequestsView: View {
    var embedded = false
    @Environment(AppState.self) private var state
    @Environment(\.palette) private var palette

    @State private var isShowingProfile = false

    var body: some View {
        Group {
            if embedded {
                listContent
            } else {
                ScrollView { listContent }
                    .scrollBounceBehavior(.always, axes: .vertical)
                    .scrollIndicators(.hidden)
                    .refreshable { await state.refresh() }
            }
        }
        .navigationTitle(embedded ? "" : "Pull requests")
        .navigationBarTitleDisplayMode(.large)
        .screenBackground()
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .topBarTrailing) {
                    ProfileButton { isShowingProfile = true }
                }
            }
        }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }

    private var listContent: some View {
        LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
            if let error = state.snapshot.errorMessage {
                RequestFailure(message: error) { await state.refresh() }
            }
            if state.snapshot.lastRefreshedAt == nil {
                if state.isRefreshing { ProgressView("Loading pull requests…") }
                else if state.snapshot.errorMessage == nil {
                    EmptyState(title: "Pull requests not loaded", message: "Refresh to read GitHub.")
                }
            } else if state.snapshot.pullRequests.isEmpty {
                EmptyState(
                    title: "No open pull requests",
                    message: "GitHub reports no open pull requests.",
                    symbol: "checkmark.circle",
                    tint: palette.positive
                )
            } else {
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(state.snapshot.pullRequests.enumerated()), id: \.element.id) { index, pullRequest in
                            if index > 0 { Divider().overlay(palette.border) }
                            PullRequestCard(pullRequest: pullRequest)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, embedded ? 0 : Metrics.gutter)
        .padding(.bottom, embedded ? 0 : 28)
    }

}

private struct PullRequestCard: View {
    let pullRequest: PullRequestSummary

    @Environment(AppState.self) private var state
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: symbol)
                .font(Typeface.caption)
                .foregroundStyle(tint)
                .frame(width: 16)

            NavigationLink {
                PullRequestDetailScreen(pullRequest: pullRequest)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(pullRequest.title)
                        .font(Typeface.caption.weight(.medium))
                        .foregroundStyle(palette.textPrimary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)

                    HStack(spacing: 5) {
                        Text("#\(pullRequest.number)").monospacedDigit()
                        Text(pullRequest.authorLogin).lineLimit(1)
                        Text("·")
                        Text(RelativeTime.ago(pullRequest.createdAt))
                    }
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textTertiary)
                }
                .frame(minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if state.isBusy(pullRequest: pullRequest.number) {
                ProgressView().controlSize(.small).tint(palette.textSecondary)
            } else if pullRequest.canMerge {
                mergeButton
            } else {
                Pill(text: readinessLabel, tint: tint)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 64)
    }

    /// A button rather than a swipe action. The swipe was invisible — nothing
    /// on the row said it existed — and the thing it did deploys six hosts, so
    /// it should be something you can see before you do it. Face ID still sits
    /// in front, and the label says what merging actually causes.
    private var mergeButton: some View {
        Button {
            Task { await state.merge(pullRequest) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.merge")
                    .font(.system(size: 10, weight: .bold))
                Text("Merge")
                    .font(Typeface.footnote)
            }
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(
                Capsule().fill(palette.accentMuted)
            )
        }
        .buttonStyle(.plain)
            .accessibilityLabel("Squash merge #\(pullRequest.number). Starts deployment.")
    }

    private var symbol: String {
        if pullRequest.isDraft { return "circle.dashed" }
        return pullRequest.readiness == .conflicting
            ? "exclamationmark.triangle"
            : "arrow.trianglehead.pull"
    }

    private var tint: Color {
        if pullRequest.isDraft { return palette.textTertiary }
        switch pullRequest.readiness {
        case .mergeable: return palette.positive
        case .conflicting: return palette.warning
        case .unknown: return palette.textSecondary
        }
    }

    private var readinessLabel: String {
        if pullRequest.isDraft { return "Draft" }
        if pullRequest.readiness == .conflicting { return "Conflicts" }
        return "Waiting"
    }
}

private struct PullRequestDetailScreen: View {
    let pullRequest: PullRequestSummary

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var isShowingProfile = false

    var body: some View {
        PullRequestDescriptionView(pullRequest: pullRequest)
            .toolbar(.hidden, for: .navigationBar)
            .screenBackground()
            .safeAreaInset(edge: .top, spacing: 0) {
                ScreenHeader(
                    title: "Pull request #\(pullRequest.number)",
                    backTitle: "Deployments",
                    onBack: { dismiss() },
                    profileAction: { isShowingProfile = true }
                )
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 2)
                .padding(.bottom, 8)
                .background(palette.canvas)
            }
            .sheet(isPresented: $isShowingProfile) { ProfileView() }
    }
}
