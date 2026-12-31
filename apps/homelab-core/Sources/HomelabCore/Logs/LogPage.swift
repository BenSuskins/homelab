import Foundation

/// The Logs screen, as the server describes it.
public struct LogPage: Decodable, Sendable {
    /// Query names for the controls that aren't a `ScreenFilter`.
    enum Parameter {
        static let host = "host", level = "level", search = "search"
    }

    /// The newest lines first. A live update holds only the new ones.
    public struct List: Decodable, Sendable {
        public let summary: String
        public let levels: [Level]
        public private(set) var rows: [Row]
        /// How many rows to keep, with the new ones on top.
        let count: Int
        public let empty: ScreenEmpty?
        /// The button that drops every filter.
        public let clear: String?

        /// This update, on top of the rows that were already there.
        func following(_ older: List) -> List {
            var list = self
            list.rows = Array((rows + older.rows).prefix(count))
            return list
        }
    }

    public struct Level: Decodable, Identifiable, Sendable {
        public let value, label, tone: String
        public let count: Int
        public let disabled: Bool
        let selected: Bool

        public var id: String { value }
    }

    public struct Row: Decodable, Identifiable, Sendable {
        public let id, source, message: String
        public let level: ScreenStatus
        /// The line has no structure of its own, so it reads best as code.
        public let code: Bool
        public let detail: Detail
        let written: Double

        public var writtenAt: Date { Date(timeIntervalSince1970: written) }
    }

    public struct Detail: Decodable, Sendable {
        /// Narrows the list to where the line came from.
        public struct Isolate: Decodable, Sendable {
            public let label, name, value: String
        }

        /// Either a value or a time.
        public struct Reading: Decodable, Identifiable, Sendable {
            public let label: String
            public let value: String?
            let time: Double?

            public var id: String { label }
            public var date: Date? { time.map(Date.init(timeIntervalSince1970:)) }
        }

        public struct Table: Decodable, Identifiable, Sendable {
            public struct Row: Decodable, Sendable {
                public let key, value: String
            }

            public let heading: String
            public let count: String?
            public let rows: [Row]

            public var id: String { heading }
        }

        public let note, shape, raw: String
        public let title: String?
        public let isolate: Isolate?
        public let readings: [Reading]
        public let tables: [Table]
    }

    public let detail, search, heading: String
    public let filters: [ScreenFilter]
    public let range: ScreenFilter
    public internal(set) var list: List
}
