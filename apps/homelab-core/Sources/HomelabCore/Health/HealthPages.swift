import Foundation

/// A word for how something is doing, with the tone to draw it in.
public struct ScreenStatus: Decodable, Sendable {
    public let label, tone: String
}

/// A small chart, oldest point first.
public struct ScreenTrend: Decodable, Sendable {
    let points: [ScreenPoint]
    /// Replaces the chart when there are too few points.
    public let empty: String

    public var line: [MetricPoint] { points.map(\.metric) }
}

/// A reading at a time in Unix seconds.
struct ScreenPoint: Decodable, Sendable {
    let date, value: Double

    var metric: MetricPoint { MetricPoint(date: Date(timeIntervalSince1970: date), value: value) }
}

public struct ScreenTile: Decodable, Identifiable, Sendable {
    public let title, value, symbol, tone: String
    /// The tone of a reading that needs attention.
    public let alert: String?
    public let detail: String?
    public let trend: ScreenTrend?
    /// The place in the app that the tile leads to.
    public let opens: URL?

    public var id: String { title }
}

/// Health of the whole homelab, as the server describes it.
public struct HealthPage: Decodable, Sendable {
    static let path = "health"

    public struct Hosts: Decodable, Sendable {
        public let heading: String
        public let rows: [Row]
    }

    public struct Row: Decodable, Identifiable, Sendable {
        public let name, detail: String
        public let status: ScreenStatus
        let trend: [ScreenPoint]

        public var id: String { name }
        public var line: [MetricPoint] { trend.map(\.metric) }
    }

    public let range: ScreenFilter
    let updated: Double
    public let tiles: [ScreenTile]
    public let notice: String?
    public let hosts: Hosts?
    public let empty: ScreenEmpty?

    public var updatedAt: Date { Date(timeIntervalSince1970: updated) }
}

/// Health of one host.
public struct HostPage: Decodable, Sendable {
    public struct Summary: Decodable, Sendable {
        public let title, detail, tone: String
    }

    public struct History: Decodable, Sendable {
        public let heading, detail: String
        public let tiles: [ScreenTile]
    }

    public struct Services: Decodable, Sendable {
        public struct Row: Decodable, Identifiable, Sendable {
            public let name: String
            public let status: ScreenStatus
            public var id: String { name }
        }

        public let heading, title: String
        public let status: ScreenStatus
        public let rows: [Row]
        public let empty: ScreenEmpty?
    }

    public let empty: ScreenEmpty?
    public let summary: Summary?
    public let history: History?
    public let services: Services?

    static func path(for host: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        return HealthPage.path + "/hosts/" + (host.addingPercentEncoding(withAllowedCharacters: allowed) ?? host)
    }
}
