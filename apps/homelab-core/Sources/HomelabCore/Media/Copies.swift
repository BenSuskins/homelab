import Foundation

/// Something to look for, with the button that starts the search.
public struct CopyRow: Decodable, Sendable {
    public let title: String
    public let detail: String?
    public let action: ScreenAction?
}

/// The part of a title page that finds copies. It loads on its own, after the rest.
public struct CopiesPage: Decodable, Sendable {
    /// Opens a `SeasonCopiesPage`.
    public struct Season: Decodable, Identifiable, Sendable {
        public let title, detail, path: String
        public var id: String { path }
    }

    public let heading: String
    public let notice: String?
    public let target: CopyRow?
    public let seasons: [Season]
}

public struct SeasonCopiesPage: Decodable, Sendable {
    public let title: String
    public let notice: String?
    public let target: CopyRow
    public let episodes: [CopyRow]
    public let empty: ScreenEmpty
}
