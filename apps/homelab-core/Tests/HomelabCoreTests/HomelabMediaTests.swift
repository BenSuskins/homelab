import Foundation
import Testing
@testable import HomelabCore

@Suite("Seerr API contract")
struct HomelabMediaTests {
    @Test("login stores the media session and reuses it")
    func loginAndAuthenticatedSearch() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: ["X-Homelab-Media": "s%3Aprivate-session.signature"], data: Data("{}".utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"results":[{"id":42,"mediaType":"movie","title":"Arrival","releaseDate":"2016-11-11","overview":"A linguist meets visitors.","mediaInfo":{"status":5,"requests":[]}}]}"#.utf8)),
        ])
        let tokens = InMemoryTokenStore()
        let client = HomelabMedia(transport: transport, tokens: tokens)

        try await client.login(plexToken: "plex-token-that-is-not-stored")
        let results = try await client.search("Arrival & Dune")

        #expect(await tokens.token() == "s%3Aprivate-session.signature")
        #expect(results.map(\.title) == ["Arrival"])
        #expect(results.first?.mediaStatus == 5)
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].url?.path == "/auth/plex")
        #expect(requests[0].value(forHTTPHeaderField: "X-Homelab-Media") == nil)
        #expect(String(data: requests[0].httpBody ?? Data(), encoding: .utf8)?.contains("plex-token-that-is-not-stored") == true)
        #expect(requests[1].value(forHTTPHeaderField: "X-Homelab-Media") == "s%3Aprivate-session.signature")
        #expect(URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "query" })?.value == "Arrival & Dune")
    }

    @Test("discovers popular movies and TV and uses the endpoint's type when the result omits it")
    func discoversPopularTitles() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"totalPages":4,"results":[{"id":41,"title":"Arrival","posterPath":"/arrival.jpg","mediaInfo":{"requests":[{"status":2}]}}]}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"results":[{"id":42,"name":"Severance","firstAirDate":"2022-02-18"}]}"#.utf8)),
        ])
        let client = HomelabMedia(
            transport: transport,
            tokens: InMemoryTokenStore(token: "session")
        )

        let moviePage = try await client.popularPage(.movie, page: 2)
        let movies = moviePage.results
        let shows = try await client.popular(.tv)

        #expect(moviePage.totalPages == 4)
        #expect(movies.first?.mediaType == .movie)
        #expect(movies.first?.posterPath == "/arrival.jpg")
        #expect(movies.first?.hasRequest == true)
        #expect(shows.first?.mediaType == .tv)
        #expect(shows.first?.title == "Severance")
        #expect(shows.first?.releaseDate == "2022-02-18")
        let sent = await transport.requests
        #expect(sent.map { $0.url?.path } == ["/discover/movies", "/discover/tv"])
        let movieURL = try #require(sent.first?.url)
        #expect(URLComponents(url: movieURL, resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "page", value: "2")])
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "X-Homelab-Media") == "session" })
    }

    @Test("loads trending, upcoming, genre lists, and paginated genre results")
    func discoversAdditionalFeeds() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"totalPages":3,"results":[{"id":41,"title":"Arrival","mediaType":"movie"}]}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"totalPages":2,"results":[{"id":42,"name":"Severance","firstAirDate":"2022-02-18"}]}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"totalPages":2,"results":[{"id":41,"title":"Arrival"}]}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"[{"id":878,"name":"Science Fiction","backdrops":["/space.jpg"]}]"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"[{"id":18,"name":"Drama","backdrops":["/drama.jpg"]}]"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"totalPages":4,"results":[{"id":43,"title":"Dune","posterPath":"/dune.jpg"}]}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"totalPages":3,"results":[{"id":42,"name":"Severance"}]}"#.utf8)),
        ])
        let client = HomelabMedia(transport: transport, tokens: InMemoryTokenStore(token: "session"))

        let trending = try await client.trendingPage(.movie, page: 2)
        let upcoming = try await client.upcomingPage(.tv, page: 1)
        let upcomingMovies = try await client.upcomingPage(.movie, page: 1)
        let genres = try await client.genres(.movie)
        let tvGenres = try await client.genres(.tv)
        let genrePage = try await client.genrePage(.movie, genreID: 878, page: 3)
        let tvGenrePage = try await client.genrePage(.tv, genreID: 18, page: 2)

        #expect(trending.totalPages == 3)
        #expect(trending.results.first?.mediaType == .movie)
        #expect(upcoming.results.first?.mediaType == .tv)
        #expect(upcomingMovies.results.first?.mediaType == .movie)
        #expect(genres.first?.name == "Science Fiction")
        #expect(genres.first?.backdrops == ["/space.jpg"])
        #expect(tvGenres.first?.name == "Drama")
        #expect(genrePage.results.first?.mediaType == .movie)
        #expect(tvGenrePage.results.first?.mediaType == .tv)
        let sent = await transport.requests
        #expect(sent.map { $0.url?.path } == [
            "/discover/trending", "/discover/tv/upcoming", "/discover/movies/upcoming",
            "/discover/genreslider/movie", "/discover/genreslider/tv",
            "/discover/movies/genre/878", "/discover/tv/genre/18",
        ])
        let trendingQuery = URLComponents(url: try #require(sent[0].url), resolvingAgainstBaseURL: false)?.queryItems
        #expect(trendingQuery?.contains(URLQueryItem(name: "mediaType", value: "movie")) == true)
        #expect(trendingQuery?.contains(URLQueryItem(name: "timeWindow", value: "week")) == true)
        #expect(trendingQuery?.contains(URLQueryItem(name: "page", value: "2")) == true)
        let genreQuery = URLComponents(url: try #require(sent[5].url), resolvingAgainstBaseURL: false)?.queryItems
        #expect(genreQuery?.contains(URLQueryItem(name: "page", value: "3")) == true)
    }

    @Test("TV requests send the chosen seasons or all")
    func requestSelectedTVSeasons() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 201, headers: [:], data: Data(#"{"id":9,"status":2,"media":{"status":3}}"#.utf8)),
            .init(statusCode: 201, headers: [:], data: Data(#"{"id":10,"status":2,"media":{"status":3}}"#.utf8)),
        ])
        let client = HomelabMedia(
            transport: transport,
            tokens: InMemoryTokenStore(token: "session")
        )
        let result = try JSONDecoder().decode(SeerrSearchResult.self, from: Data(#"{"id":123,"mediaType":"tv","name":"Severance"}"#.utf8))

        let selected = try await client.request(result, seasons: .selected([1, 3]))
        let all = try await client.request(result, seasons: .all)

        #expect(selected.id == 9)
        #expect(all.id == 10)
        let requests = await transport.requests
        let selectedBody = try #require(requests[0].httpBody)
        let allBody = try #require(requests[1].httpBody)
        let selectedJSON = try #require(JSONSerialization.jsonObject(with: selectedBody) as? [String: Any])
        let allJSON = try #require(JSONSerialization.jsonObject(with: allBody) as? [String: Any])
        #expect(selectedJSON["seasons"] as? [Int] == [1, 3])
        #expect(allJSON["seasons"] == nil)
    }

    @Test("loads movie details and creates a movie request")
    func loadsMovieDetailsAndRequestsMovie() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":41,"title":"Arrival","overview":"A linguist meets visitors.","releaseDate":"2016-11-11","runtime":116,"backdropPath":"/arrival-backdrop.jpg","genres":[{"id":878,"name":"Science Fiction"}],"credits":{"cast":[{"name":"Amy Adams","character":"Louise Banks","profilePath":"/amy.jpg"}]}}"#.utf8)),
            .init(statusCode: 201, headers: [:], data: Data(#"{"id":12,"status":2,"media":{"status":3}}"#.utf8)),
        ])
        let client = HomelabMedia(
            transport: transport,
            tokens: InMemoryTokenStore(token: "session")
        )
        let result = try JSONDecoder().decode(SeerrSearchResult.self, from: Data(#"{"id":41,"mediaType":"movie","title":"Arrival"}"#.utf8))

        let details = try await client.details(for: result)
        let request = try await client.request(result, profileID: 6)

        #expect(details.title == "Arrival")
        #expect(details.overview == "A linguist meets visitors.")
        #expect(details.releaseDate == "2016-11-11")
        #expect(details.runtime == 116)
        #expect(details.backdropPath == "/arrival-backdrop.jpg")
        #expect(details.genres == ["Science Fiction"])
        #expect(details.cast.first?.name == "Amy Adams")
        #expect(details.cast.first?.character == "Louise Banks")
        #expect(details.cast.first?.profilePath == "/amy.jpg")
        #expect(request.id == 12)
        let requests = await transport.requests
        #expect(requests[0].url?.path == "/movie/41")
        #expect(requests[1].url?.path == "/request")
        let body = try #require(requests[1].httpBody)
        let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(fields["kind"] as? String == "movie")
        #expect(fields["id"] as? Int == 41)
        #expect(fields["profile"] as? Int == 6)
    }

    @Test("limits the request list to the signed-in Seerr user")
    func filtersRequestsToCurrentUser() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"viewer":{"id":7,"canManageRequests":false,"canDeleteMediaFiles":false,"canRequestAdvanced":false},"nextOffset":0,"hasMore":false,"results":[]}"#.utf8)),
        ])
        let client = HomelabMedia(
            transport: transport,
            tokens: InMemoryTokenStore(token: "session")
        )

        let requests = try await client.requests()

        #expect(requests.isEmpty)
        let sent = await transport.requests
        #expect(URLComponents(url: sent[0].url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "scope" })?.value == "mine")
    }

    @Test("loads movie and TV titles from media details")
    func loadsRequestTitles() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":41,"title":"Arrival"}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":42,"name":"Severance"}"#.utf8)),
        ])
        let client = HomelabMedia(
            transport: transport,
            tokens: InMemoryTokenStore(token: "session")
        )

        let movie = try await client.details(for: .movie, id: 41)
        let tv = try await client.details(for: .tv, id: 42)

        #expect(movie.title == "Arrival")
        #expect(tv.title == "Severance")
        let sent = await transport.requests
        #expect(sent[0].url?.path == "/movie/41")
        #expect(sent[1].url?.path == "/tv/42")
    }

    @Test("clears a Seerr session rejected with HTTP 401")
    func clearsExpiredSession() async {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 401, headers: [:], data: Data()),
        ])
        let tokens = InMemoryTokenStore(token: "expired-session")
        let client = HomelabMedia(transport: transport, tokens: tokens)

        do {
            _ = try await client.search("Arrival")
            Issue.record("Expected sign-in failure")
        } catch {
            #expect(error == SeerrFailure.signedOut)
        }

        #expect(await tokens.token() == nil)
    }

    @Test("request approval and availability remain independent")
    func decodesSeparateRequestAndAvailabilityStatuses() throws {
        let request = try JSONDecoder().decode(
            SeerrRequest.self,
            from: Data(#"{"id":3,"status":2,"media":{"status":4,"requests":[{"status":2}]}}"#.utf8)
        )

        #expect(request.status == 2)
        #expect(request.media?.status == 4)
        #expect(request.media?.requests?.first?.status == 2)
    }

    @Test("ignores people in Seerr's mixed search results")
    func ignoresPeopleInSearchResults() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"results":[{"id":8,"mediaType":"person","name":"Actor Name"},{"id":9,"mediaType":"tv","name":"The Bear"}]}"#.utf8)),
        ])
        let client = HomelabMedia(
            transport: transport,
            tokens: InMemoryTokenStore(token: "session")
        )

        let results = try await client.search("Actor")

        #expect(results.count == 1)
        #expect(results.first?.title == "The Bear")
        #expect(results.first?.mediaType == .tv)
    }

    @Test("missing Seerr session fails before network access")
    func rejectsUnauthenticatedCall() async {
        let transport = FakeServerTransport(responses: [])
        let client = HomelabMedia(transport: transport, tokens: InMemoryTokenStore())

        do {
            _ = try await client.search("Arrival")
            Issue.record("Expected sign-in failure")
        } catch {
            #expect(error == SeerrFailure.signedOut)
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test("sign-out revokes the Seerr session and clears Keychain storage")
    func signsOut() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"status":"ok"}"#.utf8)),
        ])
        let tokens = InMemoryTokenStore(token: "session")
        let client = HomelabMedia(transport: transport, tokens: tokens)

        try await client.signOut()

        #expect(await tokens.token() == nil)
        let requests = await transport.requests
        #expect(requests.first?.url?.path == "/auth/logout")
        #expect(requests.first?.value(forHTTPHeaderField: "X-Homelab-Media") == "session")
    }
}

@Suite("Seerr media availability")
struct SeerrAvailabilityTests {
    @Test("labels every known availability state")
    func labelsKnownStates() {
        #expect(SeerrMediaAvailability.label(for: 2) == "Queued")
        #expect(SeerrMediaAvailability.label(for: 3) == "Downloading")
        #expect(SeerrMediaAvailability.label(for: 4) == "Partly available")
        #expect(SeerrMediaAvailability.label(for: 5) == "Available")
        #expect(SeerrMediaAvailability.label(for: 6) == "Blocklisted")
        #expect(SeerrMediaAvailability.label(for: 7) == "Deleted")
        #expect(SeerrMediaAvailability.label(for: nil) == "Availability unknown")
        #expect(SeerrMediaAvailability.label(for: 99) == "Availability unknown")
    }
}

@Suite("Plex PIN contract")
struct MediaLoginTests {
    @Test("creates the Plex authorization URL and polls for the transient token")
    func pinLogin() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":456,"authorizationURL":"https://app.plex.tv/auth#?code=pin-code","expiresAt":4102444800}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"token":"temporary-plex-token"}"#.utf8)),
        ])
        let client = HomelabMedia(
            library: transport, clientIdentifier: "test-client-id", tokens: InMemoryTokenStore()
        )

        let grant = try await client.createGrant()
        let token = try await client.poll(grant)

        #expect(grant.id == 456)
        #expect(token == "temporary-plex-token")
        #expect(grant.authorizationURL.absoluteString.contains("app.plex.tv/auth#?"))
        #expect(grant.authorizationURL.absoluteString.contains("pin-code"))
        let requests = await transport.requests
        #expect(requests[0].url?.path == "/login")
        #expect(requests[0].value(forHTTPHeaderField: "X-Homelab-Device") == "test-client-id")
        #expect(requests[1].url?.path == "/login/456")
    }
}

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

@Suite("Seerr management")
struct SeerrManagementTests {
    @Test func requestsServerPage() async throws {
        let data = Data("""
        {"viewer":{"id":7,"canManageRequests":true,"canDeleteMediaFiles":false,"canRequestAdvanced":false},
         "nextOffset":101,"hasMore":false,"results":[{"id":101,"status":2}]}
        """.utf8)
        let transport = FakeServerTransport(responses: [.init(statusCode: 200, headers: [:], data: data)])
        let client = HomelabMedia(transport: transport, tokens: InMemoryTokenStore(token: "session"))
        let page = try await client.requestPage(all: true, offset: 100, status: .processing, mediaType: .tv)
        #expect(page.viewer.canManageRequests)
        #expect(page.nextOffset == 101)
        #expect(!page.hasMore)
        let sent = await transport.requests
        let query = URLComponents(url: sent[0].url!, resolvingAgainstBaseURL: false)?.queryItems
        for (name, value) in ["scope":"all", "offset":"100", "status":"processing", "kind":"tv"] {
            #expect(query?.contains(URLQueryItem(name: name, value: value)) == true)
        }
    }

    @Test("edits a pending TV request while retaining its service settings")
    func updateRequest() async throws {
        let fixture = Data(#"{"id":7,"status":1,"type":"tv","serverId":0,"profileId":3,"rootFolder":"/tv","languageProfileId":2,"tags":[4],"seasons":[{"seasonNumber":1}]}"#.utf8)
        let request = try JSONDecoder().decode(SeerrRequest.self, from: fixture)
        let transport = FakeServerTransport(responses: [.init(statusCode: 200, headers: [:], data: fixture)])
        let client = HomelabMedia(transport: transport, tokens: InMemoryTokenStore(token: "session"))
        _ = try await client.updateRequest(request, profileID: 5, seasons: [1, 2])
        let sent = await transport.requests
        #expect(sent.first?.httpMethod == "PUT")
        #expect(sent.first?.url?.path == "/request/7")
        let data = try #require(sent.first?.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(body.keys) == ["profile", "seasons"])
        #expect(body["profile"] as? Int == 5)
        #expect(body["seasons"] as? [Int] == [1, 2])
    }

    @Test("uses distinct endpoints for request, record and file removal")
    func removalEndpoints() async throws {
        let transport = FakeServerTransport(responses: Array(repeating: .init(statusCode: 204, headers: [:], data: Data()), count: 4))
        let client = HomelabMedia(transport: transport, tokens: InMemoryTokenStore(token: "session"))
        try await client.deleteRequest(id: 9)
        try await client.clearMediaRecord(id: 12)
        try await client.removeMediaFiles(id: 13, is4k: true)
        try await client.removeMediaFiles(id: 14, is4k: false)
        let sent = await transport.requests
        #expect(sent.map(\.httpMethod) == Array(repeating: "DELETE", count: 4))
        #expect(sent.compactMap { $0.url?.path } == [
            "/request/9", "/media/12", "/media/13/file", "/media/14/file",
        ])
        #expect(sent[2].url?.query == "is4k=true")
        #expect(sent[3].url?.query == "is4k=false")
    }

    @Test("deletes linked media files before its Seerr record and requests")
    func deleteMedia() async throws {
        let transport = FakeServerTransport(responses: Array(repeating: .init(statusCode: 204, headers: [:], data: Data()), count: 3))
        let client = HomelabMedia(transport: transport, tokens: InMemoryTokenStore(token: "session"))

        try await client.deleteMedia(id: 13, fileCopies: [false, true])

        let sent = await transport.requests
        #expect(sent.map { $0.url?.path } == [
            "/media/13/file", "/media/13/file", "/media/13",
        ])
        #expect(sent[0].url?.query == "is4k=false")
        #expect(sent[1].url?.query == "is4k=true")
    }

    @Test("exposes Seerr admin permission for media file removal")
    func adminCanDeleteMediaFiles() throws {
        let admin = try JSONDecoder().decode(HomelabMedia.Viewer.self, from: Data(#"{"id":1,"canManageRequests":false,"canRequestAdvanced":false,"canDeleteMediaFiles":true}"#.utf8))
        let requester = try JSONDecoder().decode(HomelabMedia.Viewer.self, from: Data(#"{"id":2,"canManageRequests":false,"canRequestAdvanced":false,"canDeleteMediaFiles":false}"#.utf8))

        #expect(admin.canDeleteMediaFiles)
        #expect(!requester.canDeleteMediaFiles)
    }

    @Test("preserves the session when Seerr denies request deletion")
    func deniedDeletion() async throws {
        let transport = FakeServerTransport(responses: [
            .init(statusCode: 401, headers: [:], data: Data(#"{"message":"You do not have permission to delete this request."}"#.utf8)),
        ])
        let tokens = InMemoryTokenStore(token: "session")
        let client = HomelabMedia(transport: transport, tokens: tokens)
        do {
            try await client.deleteRequest(id: 10)
            Issue.record("Expected Seerr to deny deletion")
        } catch {
            #expect(error == .rejected(status: 401, message: "You do not have permission to delete this request."))
        }
        #expect(await tokens.token() == "session")
    }

}
