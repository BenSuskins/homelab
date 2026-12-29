import HomelabCore
import SwiftUI
import WidgetKit

/// What is up and what is not. Prometheus is tailnet-only, so this widget is
/// usually drawing the reading the app last took — it says so when it is, and
/// that is still the fastest answer to "is anything down" on a home screen.
struct HomelabHealthWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HomelabHealth", provider: HealthProvider()) { entry in
            WidgetSurface(route: "health") { HealthWidgetView(entry: entry) }
        }
        .configurationDisplayName("Service health")
        .description("How many monitored endpoints are up, and which are not.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}

struct HealthEntry: TimelineEntry {
    let date: Date
    let snapshot: HealthSnapshot
    let isStale: Bool
}

struct HealthProvider: TimelineProvider {
    private static let sample = HealthSnapshot(
        services: [
            ServiceHealth(name: "plex", host: "Media", isUp: true),
            ServiceHealth(name: "grafana", host: "Monitoring", isUp: true),
        ],
        lastRefreshedAt: Date()
    )

    func placeholder(in context: Context) -> HealthEntry {
        HealthEntry(date: Date(), snapshot: Self.sample, isStale: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (HealthEntry) -> Void) {
        let cached = WidgetData.enabled("prometheus.health") ? WidgetData.healthCache.latestForWidget() : nil
        completion(HealthEntry(
            date: Date(),
            snapshot: cached ?? HealthSnapshot(),
            isStale: ReadingFreshness(updated: cached?.lastRefreshedAt, failed: false, now: Date()) != .current
        ))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HealthEntry>) -> Void) {
        guard WidgetData.enabled("prometheus.health") else {
            completion(Timeline(entries: [HealthEntry(date: Date(), snapshot: HealthSnapshot(), isStale: true)], policy: .never))
            return
        }
        let handler = UncheckedSendable(completion)

        Task {
            let entry = await Self.makeEntry()
            var entries = [entry]
            if !entry.isStale, let updated = entry.snapshot.lastRefreshedAt {
                entries.append(HealthEntry(
                    date: updated.addingTimeInterval(ReadingFreshness.lifetime),
                    snapshot: entry.snapshot, isStale: true
                ))
            }
            handler.value(Timeline(
                entries: entries,
                policy: .after(WidgetData.nextRefresh(active: entry.snapshot.downCount > 0))
            ))
        }
    }

    private static func makeEntry() async -> HealthEntry {
        let cached = WidgetData.enabled("prometheus.health") ? WidgetData.healthCache.latestForWidget() : nil
        let fetched = await WidgetData.fetchHealth()

        if let fetched { WidgetData.healthCache.servicesOnly.save(fetched) }

        return HealthEntry(
            date: Date(),
            snapshot: fetched ?? cached ?? HealthSnapshot(),
            isStale: fetched == nil
        )
    }
}

struct HealthWidgetView: View {
    let entry: HealthEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.palette) private var palette

    private var hasReading: Bool { !entry.snapshot.services.isEmpty }
    private var isHealthy: Bool { hasReading && entry.snapshot.downCount == 0 }
    private var serviceLabel: String {
        if !hasReading { return "" }
        if entry.isStale { return "Last known" }
        return isHealthy ? "all up" : "\(entry.snapshot.downCount) down"
    }
    private var tint: Color {
        guard hasReading, !entry.isStale else { return palette.textSecondary }
        return isHealthy ? palette.positive : palette.negative
    }

    private var statusSymbol: String {
        guard hasReading, !entry.isStale else { return "questionmark.circle" }
        return isHealthy ? "checkmark.circle" : "exclamationmark.triangle.fill"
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
            WidgetHeader(title: "Services", tint: tint, isStale: entry.isStale, refreshedAt: entry.snapshot.lastRefreshedAt)

            if entry.snapshot.services.isEmpty {
                Text("No reading")
                    .font(WidgetTypeface.body)
                    .foregroundStyle(palette.textSecondary)
                Text(entry.snapshot.serviceReadIssue?.message ?? "Open the app on the tailnet")
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(palette.textTertiary)
            } else {
                Text(entry.snapshot.serviceCountLabel)
                    .font(WidgetTypeface.metric)
                    .foregroundStyle(palette.textPrimary)
                Text(serviceLabel)
                    .font(WidgetTypeface.detail.weight(.medium))
                    .foregroundStyle(isHealthy ? palette.textSecondary : tint)
            }

            Spacer(minLength: 0)

            if let first = entry.snapshot.downServices.first {
                Text(first.name)
                    .font(WidgetTypeface.detail.weight(.medium))
                    .foregroundStyle(palette.negative)
                    .lineLimit(1)
            } else if let refreshed = entry.snapshot.lastRefreshedAt {
                Text(RelativeTime.ago(refreshed, now: entry.date))
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(palette.textTertiary)
            }
        }
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeader(title: "Service health", tint: tint, isStale: entry.isStale, refreshedAt: entry.snapshot.lastRefreshedAt)

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    if hasReading {
                        Text(entry.snapshot.serviceCountLabel)
                            .font(WidgetTypeface.metric)
                            .foregroundStyle(palette.textPrimary)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No reading").font(WidgetTypeface.title).foregroundStyle(palette.textSecondary)
                            Text(entry.snapshot.serviceReadIssue?.message ?? "Open the app on the tailnet").font(WidgetTypeface.detail).foregroundStyle(palette.textSecondary)
                        }
                    }
                    Text(serviceLabel)
                        .font(WidgetTypeface.detail.weight(.medium))
                        .foregroundStyle(isHealthy ? palette.textSecondary : tint)
                }

                VStack(alignment: .leading, spacing: 4) {
                    if entry.snapshot.downServices.isEmpty {
                        ForEach(entry.snapshot.servicesByHost.prefix(4), id: \.host) { group in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(tint)
                                    .frame(width: 8, height: 8)
                                Text(group.host)
                                    .font(WidgetTypeface.detail)
                                    .foregroundStyle(palette.textSecondary)
                                Spacer(minLength: 0)
                                Text("\(group.services.count)")
                                    .font(WidgetTypeface.detail.monospacedDigit())
                                    .foregroundStyle(palette.textTertiary)
                            }
                        }
                    } else {
                        ForEach(entry.snapshot.downServices.prefix(4)) { service in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(palette.negative)
                                    .frame(width: 8, height: 8)
                                Text(service.name)
                                    .font(WidgetTypeface.detail.weight(.medium))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer(minLength: 0)
                                Text(service.host)
                                    .font(WidgetTypeface.detail)
                                    .foregroundStyle(palette.textTertiary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 0)

            if let refreshed = entry.snapshot.lastRefreshedAt {
                Text("Read \(RelativeTime.ago(refreshed, now: entry.date))")
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(palette.textTertiary)
            }
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: statusSymbol)
                    .font(WidgetTypeface.detail.weight(.medium))
                Text("Services")
                    .font(WidgetTypeface.body.weight(.semibold))
            }
            Text(inlineText)
                .font(WidgetTypeface.body)
            if let first = entry.snapshot.downServices.first {
                Text("\(first.name) · \(first.host)")
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var inlineText: String {
        guard !entry.snapshot.services.isEmpty else { return "Services · no reading" }
        if entry.isStale { return "Last known · \(entry.snapshot.serviceCountLabel)" }
        return isHealthy
            ? "\(entry.snapshot.services.count) services up"
            : "\(entry.snapshot.downCount) of \(entry.snapshot.services.count) down"
    }
}
