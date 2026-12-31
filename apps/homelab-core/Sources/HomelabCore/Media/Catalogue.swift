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

/// What is going on now, for the top of the Media tab.
public struct ActivityPage: Decodable, Sendable {
    public static let path = "media/activity"

    /// Opens the screen for `view`.
    public struct Row: Decodable, Identifiable, Sendable {
        public let view, title, symbol, tone: String
        public let detail: String?
        public var id: String { view }
    }

    public let rows: [Row]
}

public struct DiscoverPage: Decodable, Sendable {
    public static let path = "media/discover"

    /// Points at a `TitlesPage`, or at a `GenresPage` when `genres` is set.
    public struct Row: Decodable, Hashable, Identifiable, Sendable {
        /// Names the row in its section. `title` names the page that it opens.
        public let label, title, path: String
        public let genres: Bool
        public var id: String { path }
    }

    /// One of several alternatives. `featured` is the path of a `TitlesPage` to show straight away.
    public struct Section: Decodable, Identifiable, Sendable {
        public let label, featured: String
        public let rows: [Row]
        public var id: String { label }
    }

    public let search, suggestions, heading: String
    public let sections: [Section]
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
        public var row: DiscoverPage.Row { .init(label: title, title: title, path: path, genres: false) }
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

    public let title: String
    /// A mix of every shelf.
    public let titles: [MediaTitle]
    /// The same titles again, each shelf named for the reason they were picked.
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
    public let symbol, label, tone: String
    public let detail: String?
    public let progress: Double?
}

public struct TitlePage: Decodable, Sendable {
    public struct CastMember: Decodable, Sendable {
        public let name: String
        public let photo: String?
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

    public let title, summary: String
    public let overview, poster, backdrop: String?
    public let trailer: ScreenLink?
    public let cast: [CastMember]
    /// Plays the title.
    public let library: ScreenLink?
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
        public let detail, tone: String?
        public let status: RequestStatus?
        /// Missing when the server doesn't know which title this is.
        public let path, card: String?
    }

    public struct Section: Decodable, Identifiable, Sendable {
        public let heading: String
        public private(set) var requests: [Request]
        public var id: String { heading }

        /// Adds the same section of the next page, without what is already here.
        mutating func append(_ next: Section) {
            let known = Set(requests.map(\.id))
            requests += next.requests.filter { !known.contains($0.id) }
        }
    }

    public let title: String
    public let summary: Summary
    public let filters: [ScreenFilter]
    /// Something is left out by a filter.
    public let filtered: Bool
    public let sections: [Section]
    public let next: String?
    public let empty: ScreenEmpty

    /// Joins the next page onto a list. Every page has the same sections in the same order.
    public static func join(_ sections: [Section], _ next: [Section]) -> [Section] {
        guard sections.count == next.count else { return next }
        return zip(sections, next).map { section, more in
            var joined = section
            joined.append(more)
            return joined
        }
    }

    /// The same list with one filter changed.
    public func path(choosing value: String, for name: String) -> String {
        let query = filters.map { $0.name + "=" + QueryEncoding.escape($0.name == name ? value : $0.selected) }
        return Self.path + "?" + query.joined(separator: "&")
    }
}

/// Makes or edits a request.
public struct OrderForm: Decodable, Identifiable, Sendable {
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

    public var id: String { path }
    /// There is something to choose before sending it.
    public var hasChoices: Bool { !quality.options.isEmpty || seasons?.options.isEmpty == false }
}

/// What the person has chosen in an `OrderForm` so far.
public struct Order: Encodable, Equatable, Sendable {
    public var quality: Int?
    public private(set) var everySeason: Bool
    public private(set) var seasons: Set<Int>
    private let choosesSeasons: Bool
    private let offersEverySeason: Bool
    private let offered: Set<Int>

    public init(form: OrderForm) {
        quality = form.quality.selected
        choosesSeasons = form.seasons != nil
        offersEverySeason = form.seasons?.all != nil
        offered = Set(form.seasons?.options.map(\.number) ?? [])
        everySeason = offersEverySeason
        seasons = Set(form.seasons?.selected ?? [])
    }

    public func includes(_ season: Int) -> Bool { everySeason || seasons.contains(season) }

    /// Adds or removes one season. Adding the last one means every season again.
    public mutating func toggle(_ season: Int) {
        let chosen = everySeason ? offered : seasons
        seasons = chosen.symmetricDifference([season])
        everySeason = offersEverySeason && seasons == offered
        if everySeason { seasons = [] }
    }

    public mutating func toggleEverySeason() {
        everySeason.toggle()
        seasons = []
    }

    public var isComplete: Bool { !choosesSeasons || everySeason || !seasons.isEmpty }

    private enum CodingKeys: String, CodingKey { case quality, seasons }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(quality, forKey: .quality)
        if choosesSeasons && !everySeason { try container.encode(seasons.sorted(), forKey: .seasons) }
    }
}
