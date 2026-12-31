import Foundation

/// A widget, as the server describes it. A widget often can't reach the server, so the page
/// also says what to show once it is too old.
public struct WidgetPage: Decodable, Sendable {
    public struct Face: Decodable, Sendable {
        public let tone: String
        public let small: Small
        public let wide: Wide
        public let lock: Lock
    }

    /// Shows one thing. `value` is a number to draw large, and `title` is a name.
    public struct Small: Decodable, Sendable {
        public let heading: String
        public let value, title, footnote, footnoteTone: String?
        /// One tone for each thing behind the summary.
        public let bars: [String]?
        let detail: String
        let time: Double?

        public func caption(now: Date) -> String { dated(detail, time, now) }
    }

    public struct Wide: Decodable, Sendable {
        public let heading: String
        public let value, detail, empty, footnote: String?
        public let rows: [Row]
    }

    public struct Row: Decodable, Sendable {
        public let title, tone: String
        let detail: String?
        let time: Double?

        public func caption(now: Date) -> String { dated(detail ?? "", time, now) }
    }

    /// The Lock Screen has no colour, so `symbol` says how things are.
    public struct Lock: Decodable, Sendable {
        public let symbol, short, heading, title, inline: String
        let detail: String?
        let time: Double?

        public func caption(now: Date) -> String { dated(detail ?? "", time, now) }
    }

    let updated, expires: Double
    let refresh: Int
    let now, expired: Face

    public var updatedAt: Date { Date(timeIntervalSince1970: updated) }
    public var expiresAt: Date { Date(timeIntervalSince1970: expires) }
    /// How long to leave before the next look.
    public var pause: TimeInterval { TimeInterval(refresh) }

    public func isExpired(at date: Date) -> Bool { date >= expiresAt }
    public func face(at date: Date) -> Face { isExpired(at: date) ? expired : now }
}

/// Adds how long ago something was, which only the widget knows when it is drawn.
private func dated(_ text: String, _ time: Double?, _ now: Date) -> String {
    guard let time else { return text }
    return text + " · " + RelativeTime.ago(Date(timeIntervalSince1970: time), now: now)
}
