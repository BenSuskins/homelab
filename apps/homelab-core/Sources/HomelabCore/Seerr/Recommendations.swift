import Foundation

/// Titles and shelves appear in the order supplied by Homelab.
public struct RecommendationShelf: Decodable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let titles: [SeerrSearchResult]
}

public struct MediaBadge: Decodable, Sendable, Equatable {
    public let symbol: String
    public let label: String
    public let tone: String
}

public struct TitlePresentation: Decodable, Sendable {
    public let details: SeerrMediaDetails
    public let current: SeerrRequest?
    public let requested, remaining: [SeerrSeason]
    public let editSeasons: [Int]
    public let seasonHeading: String
    public let requestLabel, notice: String?
    public let more: Bool
    public let requestProfile: Int?
    public let quality, defaultLabel: String
    public let profiles: [HomelabMedia.QualityProfile]
    public let edit, deleteRequest: Bool
    public let deleteTitle: Int?
    public let summary: String
}

public struct MediaRow: Codable, Hashable, Identifiable, Sendable {
    public let source: String
    public let kind: SeerrMediaType
    public let title: String
    public var id: String { source + "-" + kind.rawValue }
}
