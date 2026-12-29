import HomelabCore
import SwiftUI
import WidgetKit

/// The workflows, at four sizes plus the lock screen. The question it answers
/// is the menu bar glyph's: do I need to open this?
struct HomelabStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HomelabStatus", provider: StatusProvider()) { entry in
            WidgetSurface(route: "home") { StatusWidgetView(entry: entry) }
        }
        .configurationDisplayName("Workflows")
        .description("Update, Terraform and Clean — what each one last did.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}

struct StatusEntry: TimelineEntry {
    let date: Date
    let snapshot: StatusSnapshot
    /// A refresh failed or the timeline has passed the freshness limit.
    let isStale: Bool
}

struct StatusProvider: TimelineProvider {
    var placement = "github.status"

    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: Date(), snapshot: .placeholder, isStale: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        let cached = WidgetData.enabled(placement) ? (WidgetData.snapshotCache.load() ?? .placeholder) : .placeholder
        completion(StatusEntry(
            date: Date(),
            snapshot: cached,
            isStale: cached.freshness(at: Date()) != .current
        ))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        guard WidgetData.enabled(placement) else {
            completion(Timeline(entries: [StatusEntry(date: Date(), snapshot: .placeholder, isStale: true)], policy: .never))
            return
        }
        let handler = UncheckedSendable(completion)

        Task {
            let entry = await Self.makeEntry()
            var entries = [entry]
            if !entry.isStale, let updated = entry.snapshot.lastRefreshedAt {
                entries.append(StatusEntry(
                    date: updated.addingTimeInterval(ReadingFreshness.lifetime),
                    snapshot: entry.snapshot, isStale: true
                ))
            }
            handler.value(Timeline(
                entries: entries,
                policy: .after(WidgetData.nextRefresh(active: entry.snapshot.hasActiveRun))
            ))
        }
    }

    /// `static` so the `Task` above captures nothing but the boxed handler.
    private static func makeEntry() async -> StatusEntry {
        let cached = WidgetData.snapshotCache.load()
        let fetched = await WidgetData.fetchStatus()

        // A failed fetch falls back to the cache rather than blanking — on a
        // locked device the Keychain is unreadable by design, and that is the
        // normal case for a widget, not an error.
        if let fetched { WidgetData.snapshotCache.save(fetched) }

        return StatusEntry(
            date: Date(),
            snapshot: fetched ?? cached ?? .placeholder,
            isStale: fetched == nil
        )
    }
}

struct StatusWidgetView: View {
    let entry: StatusEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.palette) private var palette

    private var glyph: GlyphState { entry.snapshot.glyph }
    private var tint: Color {
        entry.isStale || entry.snapshot.lastRefreshedAt == nil ? palette.textSecondary : palette.color(for: glyph)
    }

    /// The worst row is the one worth showing: the widget answers "do I need to
    /// open this?", exactly as the menu bar glyph does.
    private var headline: RunRow? {
        entry.snapshot.runRows.max { rank($0.status) < rank($1.status) }
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Text(inlineText)
        case .accessoryCircular:
            circular
        case .accessoryRectangular:
            rectangular
        case .systemSmall:
            small
        default:
            wide
        }
    }

    // MARK: Home screen

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            WidgetHeader(title: "Homelab", tint: tint, isStale: entry.isStale, refreshedAt: entry.snapshot.lastRefreshedAt)

            if entry.snapshot.lastRefreshedAt == nil {
                Text("Status unknown")
                    .font(WidgetTypeface.body)
                    .foregroundStyle(palette.textSecondary)
            } else if let headline {
                Text(entry.isStale ? "Last known · \(headline.workflow.displayName)" : headline.workflow.displayName)
                    .font(WidgetTypeface.title)
                    .foregroundStyle(palette.textPrimary)
                Text(headline.subtitle(now: entry.date))
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            } else {
                Text("No data yet")
                    .font(WidgetTypeface.body)
                    .foregroundStyle(palette.textSecondary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                ForEach(entry.snapshot.runRows) { row in
                    Capsule()
                        .fill(entry.isStale ? palette.textSecondary : palette.color(for: row.status))
                        .frame(height: 4)
                }
            }
        }
    }

    private var wide: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeader(
                title: headlineText,
                tint: tint,
                isStale: entry.isStale,
                refreshedAt: entry.snapshot.lastRefreshedAt
            )

            if entry.snapshot.lastRefreshedAt == nil {
                Text("Waiting for GitHub")
                    .font(WidgetTypeface.body)
                    .foregroundStyle(palette.textSecondary)
                Spacer(minLength: 0)
            } else {
            VStack(spacing: family == .systemLarge ? 12 : 4) {
                ForEach(entry.snapshot.runRows) { row in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(entry.isStale ? palette.textSecondary : palette.color(for: row.status))
                            .frame(width: 8, height: 8)
                        Text(row.workflow.displayName)
                            .font(WidgetTypeface.body.weight(.medium))
                            .foregroundStyle(palette.textPrimary)
                        Spacer(minLength: 4)
                        Text(row.subtitle(now: entry.date))
                            .font(WidgetTypeface.detail)
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }
                }
            }

            if family == .systemLarge {
                Spacer(minLength: 0)

                if entry.snapshot.pullRequests.isEmpty {
                    Text("No open pull requests")
                        .font(WidgetTypeface.detail)
                        .foregroundStyle(palette.textTertiary)
                } else {
                    Text("\(entry.snapshot.pullRequests.count) open pull requests")
                        .font(WidgetTypeface.detail)
                        .foregroundStyle(palette.textTertiary)
                }
            }

            Spacer(minLength: 0)

            if let refreshed = entry.snapshot.lastRefreshedAt {
                Text("Updated \(RelativeTime.ago(refreshed, now: entry.date))")
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(palette.textTertiary)
            }
            }
        }
    }

    // MARK: Lock screen

    /// Accessory families render tinted or monochrome, so these carry no colour
    /// of their own — the symbol does the work.
    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 2) {
                Image(systemName: entry.isStale || entry.snapshot.lastRefreshedAt == nil ? "questionmark.circle" : glyph.symbolName)
                    .font(WidgetTypeface.body.weight(.medium))
                Text(shortStatus)
                    .font(WidgetTypeface.detail.weight(.semibold))
            }
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: entry.isStale ? "questionmark.circle" : glyph.symbolName)
                    .font(WidgetTypeface.detail.weight(.medium))
                Text("Homelab")
                    .font(WidgetTypeface.body.weight(.semibold))
            }
            if entry.snapshot.lastRefreshedAt == nil {
                Text("Status unknown").font(WidgetTypeface.body).foregroundStyle(palette.textSecondary)
            } else if let headline {
                Text(entry.isStale ? "Last known · \(headline.workflow.displayName)" : headline.workflow.displayName)
                    .font(WidgetTypeface.body)
                Text(headline.subtitle(now: entry.date))
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var inlineText: String {
        guard entry.snapshot.lastRefreshedAt != nil, let headline else { return "Homelab · status unknown" }
        if entry.isStale { return "Homelab · out of date" }
        return "\(headline.workflow.displayName) · \(RunStatusPresentation(headline.status).label)"
    }

    // MARK: Wording

    private var headlineText: String {
        guard entry.snapshot.lastRefreshedAt != nil else { return "Status unknown" }
        if entry.isStale { return "Last known status" }
        return switch glyph {
        case .ok: "All green"
        case .running: "Running"
        case .failed: "Needs attention"
        }
    }

    private var shortStatus: String {
        guard entry.snapshot.lastRefreshedAt != nil else { return "WAIT" }
        if entry.isStale { return "OLD" }
        return switch glyph {
        case .ok: "OK"
        case .running: "RUN"
        case .failed: "FAIL"
        }
    }

    private func rank(_ status: RunStatus) -> Int {
        switch status {
        case .failed: 3
        case .running, .queued: 2
        case .awaitingApproval: 1
        case .succeeded, .cancelled, .never: 0
        }
    }
}
