import Foundation

/// A film or series in a list. `path` opens its page.
public struct MediaTitle: Decodable, Identifiable, Equatable, Sendable {
    public let path: String
    public let title: String
    public let overview: String?
    public let poster: String?
    public let badge: AddonComponent?

    public var id: String { path }

    public init(path: String, title: String, overview: String?, poster: String?, badge: AddonComponent?) {
        self.path = path
        self.title = title
        self.overview = overview
        self.poster = poster
        self.badge = badge
    }
}

public struct DiscoverPage: Decodable, Sendable {
    public static let path = "media/discover"

    /// Points at a `TitlesPage`, or at a `GenresPage` when `genres` is set.
    public struct Row: Decodable, Hashable, Identifiable, Sendable {
        public let title, path: String
        public let genres: Bool
        public var id: String { path }
    }

    public let search: String
    public let suggestions: String
    public let rows: [Row]
}

public struct TitlesPage: Decodable, Sendable {
    public let title: String
    public let titles: [MediaTitle]
    public let next: String?
    public let empty: ScreenEmpty
}

public struct GenresPage: Decodable, Sendable {
    public struct Genre: Decodable, Identifiable, Sendable {
        public let path, title: String
        public let image: String?
        public var id: String { path }
        public var row: DiscoverPage.Row { .init(title: title, path: path, genres: false) }
    }

    public let title: String
    public let genres: [Genre]
}

public struct SuggestionsPage: Decodable, Sendable {
    public struct Shelf: Decodable, Identifiable, Sendable {
        public let title: String
        public let titles: [MediaTitle]
        public var id: String { title }
    }

    public let shelves: [Shelf]
}

public struct SearchPage: Decodable, Sendable {
    public struct Group: Decodable, Identifiable, Sendable {
        public let label: String
        public let titles: [MediaTitle]
        public let empty: ScreenEmpty
        public var id: String { label }
    }

    public let groups: [Group]

    public static func path(for query: String) -> String {
        "media/search?query=" + QueryEncoding.escape(query)
    }
}

public struct MatchPage: Decodable, Sendable {
    public let title: MediaTitle?
}

public struct RequestStatus: Decodable, Sendable {
    public let badges: [AddonComponent]
    public let transfer: String?
    public let progress: Double?
}

public struct TitlePage: Decodable, Sendable {
    public struct CastMember: Decodable, Sendable {
        public let name: String
        public let character, photo: String?
    }

    public struct Season: Decodable, Identifiable, Sendable {
        public let number: Int
        public let title: String
        public let detail: String?
        public var id: Int { number }
    }

    public struct Seasons: Decodable, Sendable {
        public let heading: String
        public let rows: [Season]
    }

    public struct Management: Decodable, Sendable {
        public let heading: String
        public let edit: OrderForm?
        public let actions: [ScreenAction]
    }

    public let title, summary, genres: String
    public let overview, poster, backdrop: String?
    public let trailer: ScreenLink?
    public let cast: [CastMember]
    public let status: RequestStatus?
    public let seasons: Seasons?
    public let quality, notice: String?
    public let request: OrderForm?
    public let manage: Management?
    /// The path of a `CopiesPage`, for people who may look for copies.
    public let search: String?
}

public struct RequestsPage: Decodable, Sendable {
    public static let path = "media/requests"

    public struct Summary: Decodable, Sendable {
        public let count, headline, detail: String
        public let empty: Bool
    }

    public struct Request: Decodable, Identifiable, Sendable {
        public let id: Int
        public let title: String
        public let subtitle: String?
        public let badge: AddonComponent?
        public let status: RequestStatus
        /// Missing when the server doesn't know which title this is.
        public let path, card: String?
    }

    public let title: String
    public let summary: Summary
    public let filters: [ScreenFilter]
    public let requests: [Request]
    public let next: String?
    public let empty: ScreenEmpty

    /// The same list with one filter changed.
    public func path(choosing value: String, for name: String) -> String {
        let query = filters.map { $0.name + "=" + QueryEncoding.escape($0.name == name ? value : $0.selected) }
        return Self.path + "?" + query.joined(separator: "&")
    }
}

/// Makes or edits a request.
public struct OrderForm: Decodable, Sendable {
    public struct Option: Decodable, Sendable {
        public let value: Int?
        public let label: String
    }

    public struct Quality: Decodable, Sendable {
        public let heading: String
        public let options: [Option]
        let selected: Int?
    }

    public struct Seasons: Decodable, Sendable {
        public let heading: String
        /// The label for choosing every season, where that is offered.
        public let all: String?
        public let options: [TitlePage.Season]
        let selected: [Int]
    }

    public let title, button, path: String
    public let quality: Quality
    public let seasons: Seasons?
}

/// What the person has chosen in an `OrderForm` so far.
public struct Order: Encodable, Equatable, Sendable {
    public var quality: Int?
    public var everySeason: Bool
    public var seasons: Set<Int>
    private let choosesSeasons: Bool

    public init(form: OrderForm) {
        quality = form.quality.selected
        choosesSeasons = form.seasons != nil
        everySeason = form.seasons?.all != nil
        seasons = Set(form.seasons?.selected ?? [])
    }

    public var isComplete: Bool { !choosesSeasons || everySeason || !seasons.isEmpty }

    private enum CodingKeys: String, CodingKey { case quality, seasons }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(quality, forKey: .quality)
        if choosesSeasons && !everySeason { try container.encode(seasons.sorted(), forKey: .seasons) }
    }
}
