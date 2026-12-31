import Foundation
import Testing
@testable import HomelabCore

actor FakeServerTransport: ServerTransport {
    private var responses: [ServerResponse]
    private(set) var requests: [URLRequest] = []

    init(responses: [ServerResponse]) { self.responses = responses }

    func send(_ request: URLRequest) async throws -> ServerResponse {
        requests.append(request)
        guard !responses.isEmpty else { throw URLError(.cannotConnectToHost) }
        return responses.removeFirst()
    }
}

struct MediaSessionTests {
    @Test func keepsTheRenewedSession() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 204, headers: ["X-Homelab-Media": "first"], data: Data()),
            .init(statusCode: 200, headers: ["x-homelab-media": "second"], data: Data(#"{"shelves":[]}"#.utf8)),
        ])
        let tokens = InMemoryTokenStore()
        let screens = ScreenClient(transport: transport, session: tokens)
        let notice = try await screens.post("media/session", form: ["token": "library"])
        #expect(notice == nil)
        let page: SuggestionsPage = try await screens.load("media/discover/suggestions")
        #expect(page.shelves.isEmpty)
        #expect(await tokens.token() == "second")
        let sent = await transport.requests
        #expect(sent.map { $0.value(forHTTPHeaderField: "X-Homelab-Media") } == [nil, "first"])
    }

    @Test func forgetsTheSessionOnlyWhenAskedToSignIn() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 403, headers: [:], data: Data(#"{"message":"Not yours."}"#.utf8)),
            .init(statusCode: 401, headers: [:], data: Data(#"{"message":"Sign in.","signIn":true}"#.utf8)),
        ])
        let tokens = InMemoryTokenStore(token: "session")
        let screens = ScreenClient(transport: transport, session: tokens)
        let denied = await #expect(throws: ScreenFailure.self) { try await screens.post("media/requests/1/delete") }
        #expect(denied?.message == "Not yours.")
        #expect(await tokens.token() == "session")
        let expired = await #expect(throws: ScreenFailure.self) { try await screens.post("media/requests/1/delete") }
        #expect(expired?.needsSignIn == true)
        #expect(await tokens.token() == nil)
    }
}

struct CatalogueTests {
    private func form(_ json: String) throws -> OrderForm {
        try JSONDecoder().decode(OrderForm.self, from: Data(json.utf8))
    }

    private func sent(_ order: Order) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(order), as: UTF8.self)
    }

    @Test func ordersEverySeasonUnlessSomeAreChosen() throws {
        var order = Order(form: try form("""
        {"title":"Request title","button":"Request title","path":"media/titles/tv/8/request",
         "quality":{"heading":"Quality","options":[{"label":"Default"},{"value":4,"label":"HD"}]},
         "seasons":{"heading":"Seasons","all":"All seasons","options":[{"number":2,"title":"Season 2"}],"selected":[]}}
        """))
        #expect(order.isComplete)
        #expect(try sent(order) == "{}")
        order.everySeason = false
        #expect(!order.isComplete)
        order.seasons = [3, 2]
        order.quality = 4
        #expect(try sent(order) == #"{"quality":4,"seasons":[2,3]}"#)
    }

    @Test func keepsWhatTheServerSelected() throws {
        let order = Order(form: try form("""
        {"title":"Edit title","button":"Save","path":"media/requests/5",
         "quality":{"heading":"Quality","options":[],"selected":9},
         "seasons":{"heading":"Requested seasons","options":[],"selected":[1]}}
        """))
        #expect(try sent(order) == #"{"quality":9,"seasons":[1]}"#)
    }

    @Test func filmsHaveNoSeasons() throws {
        let order = Order(form: try form("""
        {"title":"Request title","button":"Request title","path":"p","quality":{"heading":"Quality","options":[]}}
        """))
        #expect(order.isComplete)
        #expect(try sent(order) == "{}")
    }

    @Test func changesOneFilterAtATime() throws {
        let page = try JSONDecoder().decode(RequestsPage.self, from: Data("""
        {"title":"All requests","summary":{"count":"2","headline":"2 ready","detail":"2 ready","empty":false},
         "filters":[{"name":"scope","label":"Requests","selected":"all","options":[{"value":"all","label":"All"}]},
                    {"name":"status","label":"Status","menu":true,"selected":"all","options":[]}],
         "requests":[],"empty":{"title":"None","message":"None","symbol":"tray"}}
        """.utf8))
        #expect(page.path(choosing: "ready", for: "status") == "media/requests?scope=all&status=ready")
        #expect(page.filters.map(\.isMenu) == [false, true])
    }

    @Test func followsASearchToItsEnd() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"message":"Searching…","next":"media/search/tv/progress/2","wait":2}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"message":"Nothing suitable was found.","tone":"warning"}"#.utf8)),
        ])
        let screens = ScreenClient(transport: transport)
        let started: ScreenProgress = try await screens.submit("media/search/tv/5/seasons/1")
        #expect(started.delay == .seconds(2))
        let ended: ScreenProgress = try await screens.load(try #require(started.next))
        #expect(ended.next == nil)
        #expect(ended.tone == "warning")
        #expect(await transport.requests.map(\.httpMethod) == ["POST", "GET"])
    }

    @Test func readsASeasonWithEpisodesThatHaveNotAired() throws {
        let page = try JSONDecoder().decode(SeasonCopiesPage.self, from: Data("""
        {"title":"Season 1","target":{"title":"Whole season","action":{"label":"Search","path":"p","disabled":true}},
         "episodes":[{"title":"1. Soon","detail":"Airs 2 May 2027"}],
         "empty":{"title":"No episodes yet","message":"Pull down to refresh.","symbol":"tv"}}
        """.utf8))
        #expect(page.target.action?.isDisabled == true)
        #expect(page.episodes.first?.action == nil)
    }

    @Test func asksBeforeTakingARejectedRelease() throws {
        let page = try JSONDecoder().decode(ReleasesPage.self, from: Data("""
        {"title":"Releases","progress":{"message":"1 release."},"releases":[{"title":"Huge.Release","detail":"80 GB",
         "notes":["Too large"],"action":{"label":"Download","confirm":{"title":"Download anyway?","message":"Too large.",
         "actions":[{"label":"Download anyway","path":"media/releases/movie/1/0"}]}}}]}
        """.utf8))
        let release = try #require(page.releases.first)
        #expect(release.notes == ["Too large"])
        #expect(release.action?.path == nil)
        #expect(release.action?.confirm?.actions.first?.path == "media/releases/movie/1/0")
        #expect(page.progress.next == nil)
    }

    @Test func escapesTheSearch() {
        #expect(SearchPage.path(for: "Zelda + more") == "media/search?query=Zelda%20%2B%20more")
    }

    @Test func demoAnswersEveryScreen() async throws {
        let screens = ScreenClient(transport: DemoMediaTransport())
        let discover: DiscoverPage = try await screens.load(DiscoverPage.path)
        for row in discover.rows {
            if row.genres {
                let page: GenresPage = try await screens.load(row.path)
                let genre = try #require(page.genres.first)
                let titles: TitlesPage = try await screens.load(genre.path)
                #expect(!titles.titles.isEmpty)
            } else {
                let page: TitlesPage = try await screens.load(row.path)
                let title: TitlePage = try await screens.load(try #require(page.titles.first).path)
                #expect(title.request != nil)
            }
        }
        let _: SuggestionsPage = try await screens.load(discover.suggestions)
        let _: SearchPage = try await screens.load(SearchPage.path(for: "film"))
        let requests: RequestsPage = try await screens.load(RequestsPage.path)
        let _: MediaTitle = try await screens.load(try #require(requests.requests.first?.card))
    }
}
