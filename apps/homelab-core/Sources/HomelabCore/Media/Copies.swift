import Foundation

/// Something to look for or download, with the button that does it.
public struct CopyRow: Decodable, Sendable {
    public let title: String
    public let detail: String?
    /// Warnings about a release.
    public let notes: [String]?
    public let action: ScreenAction?
    /// Opens a `ReleasesPage`, by posting to its path.
    public let browse: ScreenAction?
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
    /// Releases on their way.
    public let downloads: [CopyRow]
}

/// The releases on offer. It is empty until `progress` has no `next`.
public struct ReleasesPage: Decodable, Sendable {
    public let title: String
    public let progress: ScreenProgress
    public let releases: [CopyRow]
}

public struct SeasonCopiesPage: Decodable, Sendable {
    public let title: String
    public let notice: String?
    public let target: CopyRow
    public let episodes: [CopyRow]
    public let empty: ScreenEmpty
}
