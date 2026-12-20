import Foundation

struct RecommendationSeed: Hashable, Sendable, Decodable {
    let type: SeerrMediaType
    let id: Int
    var key: String { "\(type.rawValue)-\(id)" }

    static func requested(_ requests: [SeerrRequest]) -> [Self] {
        requests.compactMap {
            guard let id = $0.media?.tmdbId, let type = $0.media?.mediaType ?? $0.type,
                  type != .person, id > 0 else { return nil }
            return Self(type: type, id: id)
        }
    }
}

public struct RecommendationShelf: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let titles: [SeerrSearchResult]

    static func curate(_ shelves: [Self], excluding seeds: [RecommendationSeed]) -> [Self] {
        var excluded = Set(seeds.map(\.key))
        let candidates = shelves.flatMap(\.titles)
        for item in candidates where item.hasRequest || (item.mediaStatus ?? 0) > 1 || (item.status4k ?? 0) > 1 {
            excluded.insert(item.stableID)
        }
        // Reserve well-rated, less widely reviewed titles for a separate shelf.
        let gems = candidates.filter { ($0.voteAverage ?? 0) >= 7 && (30...500).contains($0.voteCount ?? 0) }
        var gemIDs = Set<String>()
        let hidden = gems.filter { !excluded.contains($0.stableID) && gemIDs.insert($0.stableID).inserted }.prefix(8)
        if hidden.count >= 3 { excluded.formUnion(hidden.map(\.stableID)) }
        var rows: [Self] = []
        for row in shelves {
            var picks: [SeerrSearchResult] = []
            for item in row.titles where excluded.insert(item.stableID).inserted {
                picks.append(item)
                if picks.count == 10 { break }
            }
            if !picks.isEmpty { rows.append(Self(id: row.id, title: row.title, titles: picks)) }
        }
        if hidden.count >= 3 { rows.append(Self(id: "gems", title: "Hidden gems", titles: Array(hidden))) }
        return rows
    }
}

extension SeerrClient {
    public func personalPicks(plex: PlexLibraryClient, token: String?, requests: [SeerrRequest],
                              genres: [SeerrMediaType: [SeerrGenre]]) async -> [RecommendationShelf] {
        let watched: [RecommendationSeed]
        if let token { watched = (try? await plex.watched(using: token)) ?? [] }
        else { watched = [] }
        let requested = RecommendationSeed.requested(requests)
        var shelves: [RecommendationShelf] = []
        var used = Set<RecommendationSeed>()
        var counts: [SeerrMediaType: [String: Int]] = [:]
        let eligible = RecommendationSeed.requested(requests.filter { ![3, 4].contains($0.status) })
        for (source, seeds) in [("watched", watched), ("requested", eligible)] {
            var attempts = 0
            var foundShelf = false
            for seed in seeds {
                if attempts >= 3 { break }
                guard used.insert(seed).inserted else { continue }
                guard !Task.isCancelled else { return [] }
                attempts += 1
                guard let details = try? await details(for: seed.type, id: seed.id) else { continue }
                for genre in details.genres { counts[seed.type, default: [:]][genre, default: 0] += 1 }
                guard !foundShelf, let results = try? await recommendations(for: seed.type, id: seed.id), !results.isEmpty else { continue }
                shelves.append(RecommendationShelf(id: source, title: "Because you \(source) \(details.title)", titles: results))
                foundShelf = true
            }
        }
        for type in [SeerrMediaType.movie, .tv] {
            guard !Task.isCancelled else { return [] }
            let scores = counts[type] ?? [:]
            let options = (genres[type] ?? []).filter { scores[$0.name] != nil }
            guard let genre = options.max(by: { scores[$0.name, default: 0] < scores[$1.name, default: 0] }),
                  let page = try? await genrePage(type, genreID: genre.id, page: 1) else { continue }
            shelves.append(RecommendationShelf(id: type.rawValue, title: "More \(genre.name) · \(type == .movie ? "Movies" : "TV")", titles: page.results))
        }
        return RecommendationShelf.curate(shelves, excluding: watched + requested)
    }
}
