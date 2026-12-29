import HomelabCore
import SwiftUI
import WidgetKit

/// What is waiting for a decision. Renovate opens most of these, so the useful
/// distinction is not "how many" but "how many will merge cleanly" — that is
/// the number this widget leads with.
struct HomelabPullRequestsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HomelabPullRequests", provider: StatusProvider(placement: "github.pull_requests")) { entry in
            WidgetSurface(route: "pull-requests") { PullRequestWidgetView(entry: entry) }
        }
        .configurationDisplayName("Pull requests")
        .description("Open pull requests, and how many are ready to merge.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}

private extension StatusEntry {
    var pullRequests: [PullRequestSummary] { snapshot.pullRequests }
    var refreshedAt: Date? { snapshot.lastRefreshedAt }
    var mergeable: [PullRequestSummary] { pullRequests.filter(\.canMerge) }
}

struct PullRequestWidgetView: View {
    let entry: StatusEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.palette) private var palette

    private var tint: Color {
        entry.isStale || entry.mergeable.isEmpty ? palette.textSecondary : palette.accent
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Text(inlineText)
        case .accessoryRectangular:
            rectangular
        case .systemSmall:
            small
        default:
            medium
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            WidgetHeader(title: "Pull requests", tint: tint, isStale: entry.isStale, refreshedAt: entry.refreshedAt)

            if entry.refreshedAt == nil {
                Text("No GitHub reading").font(WidgetTypeface.body).foregroundStyle(palette.textSecondary)
            } else {
                Text("\(entry.pullRequests.count)")
                    .font(WidgetTypeface.metric)
                    .foregroundStyle(palette.textPrimary)
            }

            Text(summary)
                .font(WidgetTypeface.detail.weight(.medium))
                .foregroundStyle(entry.isStale || entry.mergeable.isEmpty ? palette.textSecondary : palette.accent)

            Spacer(minLength: 0)

            if let first = entry.mergeable.first ?? entry.pullRequests.first {
                Text(first.title)
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(2)
            }
        }
    }

    private var summary: String {
        guard entry.refreshedAt != nil else { return "" }
        return entry.pullRequests.isEmpty ? "none open" : "\(entry.mergeable.count) ready"
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeader(
                title: entry.refreshedAt == nil ? "Pull requests unavailable" : (entry.pullRequests.isEmpty
                    ? "No open pull requests"
                    : "\(entry.pullRequests.count) open · \(entry.mergeable.count) ready"),
                tint: entry.refreshedAt == nil ? palette.textSecondary : tint,
                isStale: entry.isStale,
                refreshedAt: entry.refreshedAt
            )

            if entry.refreshedAt == nil {
                Spacer(minLength: 0)
                Text("Waiting for GitHub")
                    .font(WidgetTypeface.body)
                    .foregroundStyle(palette.textSecondary)
                Spacer(minLength: 0)
            } else if entry.pullRequests.isEmpty {
                Spacer(minLength: 0)
                Text("Renovate will be along shortly.")
                    .font(WidgetTypeface.body)
                    .foregroundStyle(palette.textSecondary)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(sorted.prefix(3)) { pullRequest in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(pullRequest.canMerge ? palette.positive : palette.textTertiary)
                                .frame(width: 8, height: 8)
                            Text("#\(pullRequest.number)")
                                .font(WidgetTypeface.detail.weight(.semibold).monospacedDigit())
                                .foregroundStyle(palette.textSecondary)
                            Text(pullRequest.title)
                                .font(WidgetTypeface.detail)
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Ready first: the list exists to be acted on, and a draft is not
    /// something anyone is going to do anything about from a home screen.
    private var sorted: [PullRequestSummary] {
        entry.pullRequests.sorted { lhs, rhs in
            if lhs.canMerge != rhs.canMerge { return lhs.canMerge }
            return lhs.number > rhs.number
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.trianglehead.pull")
                    .font(WidgetTypeface.detail.weight(.medium))
                Text("Pull requests")
                    .font(WidgetTypeface.body.weight(.semibold))
            }
            Text(inlineText)
                .font(WidgetTypeface.body)
            if let first = sorted.first {
                Text(first.title)
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var inlineText: String {
        guard entry.refreshedAt != nil else { return "Pull requests · status unknown" }
        if entry.isStale { return "Last known · \(entry.pullRequests.count) open" }
        return entry.pullRequests.isEmpty
            ? "No open pull requests"
            : "\(entry.pullRequests.count) open · \(entry.mergeable.count) ready"
    }
}
