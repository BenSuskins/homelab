import Foundation

/// Something to look for or download, with the button that does it.
public struct CopyRow: Decodable, Identifiable, Sendable {
    public let title: String
    /// Follows the title, in lighter text.
    public let aside: String?
    public let detail: String?
    /// The release's own name. It is cut short until the row is tapped, which also shows `more`.
    public let name, more: String?
    /// Warnings about a release.
    public let notes: [String]?
    public let action: ScreenAction?
    /// Opens a `ReleasesPage`, by posting to its path.
    public let browse: ScreenAction?

    public var id: String { name ?? title }
}

/// How a season or an episode is getting on, as a symbol where there is one.
public struct CopyState: Decodable, Sendable {
    public let label: String
    public let symbol, tone: String?
}

/// Finds copies of a title. It loads on its own, after the title's page.
public struct CopiesPage: Decodable, Sendable {
    /// Opens a `SeasonCopiesPage`.
    public struct Season: Decodable, Identifiable, Sendable {
        public let title, path: String
        public let state: CopyState
        public var id: String { path }
    }

    /// Names the page on the row that opens it, beside the target's title.
    public let label: String
    public let notice: String?
    public let target: CopyRow?
    public let seasonsHeading: String
    public let seasons: [Season]
    /// Releases on their way.
    public let downloadsHeading: String
    public let downloads: [CopyRow]
}

/// The releases on offer. It is empty until `progress` has no `next`.
public struct ReleasesPage: Decodable, Sendable {
    /// Releases that would not be chosen, which open on a tap.
    public struct Rejected: Decodable, Sendable {
        public let heading, count: String
        public let releases: [CopyRow]
    }

    public let title: String
    public let progress: ScreenProgress
    public let releases: [CopyRow]
    public let rejected: Rejected?
}

public struct SeasonCopiesPage: Decodable, Sendable {
    /// Offers its actions once it is tapped.
    public struct Episode: Decodable, Identifiable, Sendable {
        public let number, title: String
        public let state: CopyState
        public let action, browse: ScreenAction?
        public var id: String { number }
    }

    public let title: String
    public let notice: String?
    public let target: CopyRow
    public let episodes: [Episode]
    public let empty: ScreenEmpty
}
