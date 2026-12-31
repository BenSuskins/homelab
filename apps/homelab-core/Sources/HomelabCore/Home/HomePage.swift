import Foundation

/// The summary at the top of Home, as the server describes it.
public struct HomePage: Decodable, Sendable {
    static let path = "home"

    public struct Overview: Decodable, Sendable {
        public let title, tone: String
        public let notes: [String]
    }

    public struct Attention: Decodable, Sendable {
        public let heading: String
        public let rows: [Alert]
    }

    public struct Alert: Decodable, Identifiable, Sendable {
        public let title, detail, tone, button: String
        public let opens: URL

        public var id: String { title + detail }
    }

    let wait: Int
    let updated: Double
    public let overview: Overview
    public let attention: Attention?
    public let tiles: [ScreenTile]

    public var updatedAt: Date { Date(timeIntervalSince1970: updated) }

    /// How long to leave before the next look.
    var delay: Duration { .seconds(max(wait, 1)) }
}
