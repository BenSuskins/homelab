import Foundation

public enum WidgetSubject: String, CaseIterable, Sendable {
    case deployments, pulls, health

    var path: String { "widgets/" + rawValue }

    /// The name that the server's layout gives this widget.
    var view: String {
        switch self {
        case .deployments: "github.status"
        case .pulls: "github.pull_requests"
        case .health: "prometheus.health"
        }
    }
}

/// Loads widgets and keeps their last pages, for when the server can't be reached.
public struct WidgetPages: Sendable {
    static let enabledKey = "enabledWidgets"

    private let client: ScreenClient
    private let caches: [WidgetSubject: ScreenCache]

    public init() {
        let group = HomelabConfiguration.iOS.appGroup ?? ""
        self.init(client: ScreenClient()) { ScreenCache(name: "widget-" + $0.rawValue, appGroup: group) }
    }

    init(client: ScreenClient, cache: (WidgetSubject) -> ScreenCache) {
        self.client = client
        caches = Dictionary(uniqueKeysWithValues: WidgetSubject.allCases.map { ($0, cache($0)) })
    }

    /// Whether the server offers this widget.
    public static func offers(_ subject: WidgetSubject) -> Bool {
        UserDefaults(suiteName: HomelabConfiguration.iOS.appGroup)?
            .stringArray(forKey: enabledKey)?.contains(subject.view) == true
    }

    public func saved(_ subject: WidgetSubject) -> WidgetPage? {
        caches[subject]?.load().flatMap { try? JSONDecoder().decode(WidgetPage.self, from: $0) }
    }

    /// The newest page there is. It is an old one when the server can't be reached.
    public func latest(_ subject: WidgetSubject) async -> WidgetPage? {
        guard let data = try? await client.data(subject.path),
              let page = try? JSONDecoder().decode(WidgetPage.self, from: data) else { return saved(subject) }
        caches[subject]?.save(data)
        return page
    }

    public func clear() { caches.values.forEach { $0.clear() } }
}
