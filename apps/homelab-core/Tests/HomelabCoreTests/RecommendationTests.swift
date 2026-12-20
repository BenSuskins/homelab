import Foundation
import Testing
@testable import HomelabCore

struct RecommendationTests {
    @Test func shelvesRespectQualityTypeAndHistory() throws {
        let titles = try JSONDecoder().decode([SeerrSearchResult].self, from: Data("""
        [{"id":1,"mediaType":"tv"},{"id":1,"mediaType":"movie"},
         {"id":2,"mediaType":"movie","mediaInfo":{"status4k":5}},
         {"id":3,"mediaType":"tv","mediaInfo":{"requests":[{"status":1}]}},
         {"id":4,"mediaType":"tv","mediaInfo":{"status":5}},
         {"id":5,"mediaType":"tv","voteAverage":8,"voteCount":120},
         {"id":6,"mediaType":"movie","voteAverage":7,"voteCount":40},
         {"id":7,"mediaType":"movie","voteAverage":9,"voteCount":350}]
        """.utf8))
        let source = RecommendationShelf(id: "watched", title: "Test", titles: titles)
        let rows = RecommendationShelf.curate([source, source], excluding: [.init(type: .tv, id: 1)])
        #expect(rows.map(\.id) == ["watched", "gems"])
        #expect(rows.flatMap(\.titles).map(\.stableID) == ["movie-1", "tv-5", "movie-6", "movie-7"])
    }
}

extension RecommendationTests {
    private struct Fixtures: ServerTransport {
        func send(_ request: URLRequest) async throws -> ServerResponse {
            let json: String
            switch request.url?.path {
            case "/movie/8": json = #"{"id":8,"title":"Arrival","genres":[{"name":"Drama"}]}"#
            case "/movie/8/recommendations": json = #"{"results":[{"id":9,"title":"First"},{"id":8,"title":"Arrival"}]}"#
            case "/discover/movies/genre/18": json = #"{"results":[{"id":9,"title":"First"},{"id":11,"title":"Second"}]}"#
            default: throw URLError(.badURL)
            }
            return .init(statusCode: 200, headers: [:], data: Data(json.utf8))
        }
    }

    @Test func requestsStillWorkWithoutPlex() async throws {
        let client = HomelabMedia(transport: Fixtures(), tokens: InMemoryTokenStore(token: "fixture"))
        let request = try JSONDecoder().decode(SeerrRequest.self, from: Data(
            #"{"id":1,"status":2,"media":{"tmdbId":8,"mediaType":"movie"}}"#.utf8))
        let rows = await client.personalPicks(token: nil,
                                              requests: [request], genres: [.movie: [SeerrGenre(id: 18, name: "Drama", backdrops: [])]])
        #expect(rows.map(\.title) == ["Because you requested Arrival", "More Drama · Movies"])
        #expect(rows.flatMap(\.titles).map(\.id) == [9, 11])
    }
}
