import HomelabCore
import SwiftUI
import WidgetKit

/// The iOS answer to the menu bar glyph: things you read without opening
/// anything. Explicitly *not* an alerting mechanism — iOS treats a refresh
/// interval as a hint and may honour it hours late, so these show what was true
/// the last time the system let them look.
///
/// The server decides what each one says. They differ only in what they are about.
@main
struct HomelabWidgetBundle: WidgetBundle {
    var body: some Widget {
        HomelabStatusWidget()
        HomelabHealthWidget()
        HomelabPullRequestsWidget()
    }
}

// The kinds identify widgets that people have already placed, so they never change.

struct HomelabStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HomelabStatus", provider: PageProvider(subject: .deployments)) { entry in
            WidgetSurface(route: "home") { WidgetFaceView(entry: entry, name: "Homelab") }
        }
        .configurationDisplayName("Workflows")
        .description("What each workflow last did.")
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline,
        ])
    }
}

struct HomelabHealthWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HomelabHealth", provider: PageProvider(subject: .health)) { entry in
            WidgetSurface(route: "health") { WidgetFaceView(entry: entry, name: "Services") }
        }
        .configurationDisplayName("Service health")
        .description("How many monitored endpoints are up, and which are not.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

struct HomelabPullRequestsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HomelabPullRequests", provider: PageProvider(subject: .pulls)) { entry in
            WidgetSurface(route: "deployments") { WidgetFaceView(entry: entry, name: "Pull requests") }
        }
        .configurationDisplayName("Pull requests")
        .description("Open pull requests, and how many are ready to merge.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

// MARK: Timeline

struct PageEntry: TimelineEntry {
    let date: Date
    /// Nil until the server has answered once.
    let page: WidgetPage?
}

struct PageProvider: TimelineProvider {
    let subject: WidgetSubject

    func placeholder(in context: Context) -> PageEntry { PageEntry(date: Date(), page: nil) }

    func getSnapshot(in context: Context, completion: @escaping (PageEntry) -> Void) {
        let page = WidgetPages.offers(subject) ? WidgetPages().saved(subject) : nil
        completion(PageEntry(date: Date(), page: page))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PageEntry>) -> Void) {
        guard WidgetPages.offers(subject) else {
            completion(Timeline(entries: [PageEntry(date: Date(), page: nil)], policy: .never))
            return
        }
        let handler = UncheckedSendable(completion)
        let subject = self.subject
        Task {
            let page = await WidgetPages().latest(subject)
            let now = Date()
            var entries = [PageEntry(date: now, page: page)]
            if let page, !page.isExpired(at: now) { entries.append(PageEntry(date: page.expiresAt, page: page)) }
            // A request, not a promise.
            handler.value(Timeline(entries: entries, policy: .after(now.addingTimeInterval(page?.pause ?? 15 * 60))))
        }
    }
}

/// Carries a value the compiler cannot prove `Sendable` across an isolation
/// boundary, for the case where the API's own contract makes it safe.
///
/// `TimelineProvider` predates `Sendable`, so its completion handler is not
/// marked as such. `Task`'s operation is a `sending` parameter, so a closure
/// capturing the handler is not Sendable and the compiler rejects the whole
/// `Task`. Boxing is what actually fixes that — the capture becomes a Sendable
/// value — where annotating the local does not, because the problem is the
/// closure, not the variable. Safe because WidgetKit calls the handler exactly
/// once, from wherever the work finished.
struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

// MARK: Shared views

/// Wraps a widget's content in the palette and the container background, so
/// every widget picks up the same appearance with one line.
struct WidgetSurface<Content: View>: View {
    let route: String
    @Environment(\.colorScheme) private var colorScheme

    private let content: Content

    init(route: String, @ViewBuilder content: () -> Content) {
        self.route = route
        self.content = content()
    }

    var body: some View {
        content
            .homelabPalette(colorScheme)
            // A widget cannot grow or scroll, so past this size it would drop rows.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .widgetURL(URL(string: "homelab://\(route)"))
            .containerBackground(for: .widget) {
                Palette.forScheme(colorScheme).canvas
            }
    }
}
