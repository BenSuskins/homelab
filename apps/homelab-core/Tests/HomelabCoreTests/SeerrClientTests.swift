import Foundation
import Testing
@testable import HomelabCore

@Suite("Seerr API contract")
struct SeerrClientTests {
    @Test("login stores the Seerr session cookie and later sends only that cookie")
    func loginAndAuthenticatedSearch() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: ["Set-Cookie": "connect.sid=s%3Aprivate-session.signature; Path=/; HttpOnly; Secure"], data: Data("{}".utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"results":[{"id":42,"mediaType":"movie","title":"Arrival","releaseDate":"2016-11-11","overview":"A linguist meets visitors.","mediaInfo":{"status":5,"requests":[]}}]}"#.utf8)),
        ])
        let tokens = InMemoryTokenStore()
        let client = SeerrClient(baseURL: URL(string: "https://seerr.test")!, transport: transport, tokens: tokens)

        try await client.login(plexToken: "plex-token-that-is-not-stored")
        let results = try await client.search("Arrival & Dune")

        #expect(await tokens.token() == "s%3Aprivate-session.signature")
        #expect(results.map(\.title) == ["Arrival"])
        #expect(results.first?.mediaStatus == 5)
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].url?.path == "/api/v1/auth/plex")
        #expect(requests[0].value(forHTTPHeaderField: "Cookie") == nil)
        #expect(String(data: requests[0].httpBody ?? Data(), encoding: .utf8)?.contains("plex-token-that-is-not-stored") == true)
        #expect(requests[1].value(forHTTPHeaderField: "Cookie") == "connect.sid=s%3Aprivate-session.signature")
        #expect(URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "query" })?.value == "Arrival & Dune")
    }

    @Test("discovers popular movies and TV and uses the endpoint's type when the result omits it")
    func discoversPopularTitles() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"totalPages":4,"results":[{"id":41,"title":"Arrival","posterPath":"/arrival.jpg","mediaInfo":{"requests":[{"status":2}]}}]}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"results":[{"id":42,"name":"Severance","firstAirDate":"2022-02-18"}]}"#.utf8)),
        ])
        let client = SeerrClient(
            baseURL: URL(string: "https://seerr.test")!,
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
        #expect(sent.map { $0.url?.path } == ["/api/v1/discover/movies", "/api/v1/discover/tv"])
        let movieURL = try #require(sent.first?.url)
        #expect(URLComponents(url: movieURL, resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "page", value: "2")])
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == "connect.sid=session" })
    }

    @Test("TV requests send the chosen seasons or all")
    func requestSelectedTVSeasons() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 201, headers: [:], data: Data(#"{"id":9,"status":2,"media":{"status":3}}"#.utf8)),
            .init(statusCode: 201, headers: [:], data: Data(#"{"id":10,"status":2,"media":{"status":3}}"#.utf8)),
        ])
        let client = SeerrClient(
            baseURL: URL(string: "https://seerr.test")!,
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
        #expect(allJSON["seasons"] as? String == "all")
    }

    @Test("loads movie details and creates a movie request")
    func loadsMovieDetailsAndRequestsMovie() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":41,"title":"Arrival","overview":"A linguist meets visitors.","releaseDate":"2016-11-11","runtime":116,"backdropPath":"/arrival-backdrop.jpg","genres":[{"id":878,"name":"Science Fiction"}],"credits":{"cast":[{"name":"Amy Adams","character":"Louise Banks","profilePath":"/amy.jpg"}]}}"#.utf8)),
            .init(statusCode: 201, headers: [:], data: Data(#"{"id":12,"status":2,"media":{"status":3}}"#.utf8)),
        ])
        let client = SeerrClient(
            baseURL: URL(string: "https://seerr.test")!,
            transport: transport,
            tokens: InMemoryTokenStore(token: "session")
        )
        let result = try JSONDecoder().decode(SeerrSearchResult.self, from: Data(#"{"id":41,"mediaType":"movie","title":"Arrival"}"#.utf8))

        let details = try await client.details(for: result)
        let request = try await client.request(result)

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
        #expect(requests[0].url?.path == "/api/v1/movie/41")
        #expect(requests[1].url?.path == "/api/v1/request")
        let body = try #require(requests[1].httpBody)
        let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(fields["mediaType"] as? String == "movie")
        #expect(fields["mediaId"] as? Int == 41)
    }

    @Test("limits the request list to the signed-in Seerr user")
    func filtersRequestsToCurrentUser() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":7}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"results":[]}"#.utf8)),
        ])
        let client = SeerrClient(
            baseURL: URL(string: "https://seerr.test")!,
            transport: transport,
            tokens: InMemoryTokenStore(token: "session")
        )

        let requests = try await client.requests()

        #expect(requests.isEmpty)
        let sent = await transport.requests
        #expect(URLComponents(url: sent[1].url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "requestedBy" })?.value == "7")
    }

    @Test("loads movie and TV titles from media details")
    func loadsRequestTitles() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":41,"title":"Arrival"}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":42,"name":"Severance"}"#.utf8)),
        ])
        let client = SeerrClient(
            baseURL: URL(string: "https://seerr.test")!,
            transport: transport,
            tokens: InMemoryTokenStore(token: "session")
        )

        let movie = try await client.details(for: .movie, id: 41)
        let tv = try await client.details(for: .tv, id: 42)

        #expect(movie.title == "Arrival")
        #expect(tv.title == "Severance")
        let sent = await transport.requests
        #expect(sent[0].url?.path == "/api/v1/movie/41")
        #expect(sent[1].url?.path == "/api/v1/tv/42")
    }

    @Test("clears a Seerr session rejected with HTTP 401")
    func clearsExpiredSession() async {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 401, headers: [:], data: Data()),
        ])
        let tokens = InMemoryTokenStore(token: "expired-session")
        let client = SeerrClient(baseURL: URL(string: "https://seerr.test")!, transport: transport, tokens: tokens)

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
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"results":[{"id":8,"mediaType":"person","name":"Actor Name"},{"id":9,"mediaType":"tv","name":"The Bear"}]}"#.utf8)),
        ])
        let client = SeerrClient(
            baseURL: URL(string: "https://seerr.test")!,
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
        let transport = SeerrStubTransport(responses: [])
        let client = SeerrClient(baseURL: URL(string: "https://seerr.test")!, transport: transport, tokens: InMemoryTokenStore())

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
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"status":"ok"}"#.utf8)),
        ])
        let tokens = InMemoryTokenStore(token: "session")
        let client = SeerrClient(baseURL: URL(string: "https://seerr.test")!, transport: transport, tokens: tokens)

        try await client.signOut()

        #expect(await tokens.token() == nil)
        let requests = await transport.requests
        #expect(requests.first?.url?.path == "/api/v1/auth/logout")
        #expect(requests.first?.value(forHTTPHeaderField: "Cookie") == "connect.sid=session")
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
struct PlexPINClientTests {
    @Test("creates the Plex authorization URL and polls for the transient token")
    func pinLogin() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 201, headers: [:], data: Data(#"{"id":456,"code":"pin-code","expires_in":300}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":456,"authToken":"temporary-plex-token"}"#.utf8)),
        ])
        let client = PlexPINClient(
            transport: transport,
            baseURL: URL(string: "https://plex.test")!,
            clientIdentifier: "test-client-id"
        )

        let grant = try await client.createGrant()
        let token = try await client.poll(grant)

        #expect(grant.id == 456)
        #expect(token == "temporary-plex-token")
        #expect(grant.authorizationURL.absoluteString.contains("app.plex.tv/auth#?"))
        #expect(grant.authorizationURL.absoluteString.contains("pin-code"))
        let requests = await transport.requests
        #expect(requests[0].url?.path == "/api/v2/pins")
        #expect(requests[0].value(forHTTPHeaderField: "X-Plex-Client-Identifier") == client.clientIdentifier)
        #expect(requests[1].url?.path == "/api/v2/pins/456")
    }
}

private actor SeerrStubTransport: SeerrHTTPTransport {
    private var responses: [SeerrHTTPResponse]
    private(set) var requests: [URLRequest] = []

    init(responses: [SeerrHTTPResponse]) { self.responses = responses }

    func send(_ request: URLRequest) async throws -> SeerrHTTPResponse {
        requests.append(request)
        guard !responses.isEmpty else { throw URLError(.cannotConnectToHost) }
        return responses.removeFirst()
    }
}
