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

@Suite("Seerr management")
struct SeerrManagementTests {
    @Test("paginates all requests for managers")
    func allRequests() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":7,"permissions":16}"#.utf8)),
            .init(statusCode: 200, headers: [:], data: Data(#"{"pageInfo":{"results":101},"results":[{"id":101,"status":2}]}"#.utf8)),
        ])
        let client = SeerrClient(transport: transport, tokens: InMemoryTokenStore(token: "session"))
        let viewer = try await client.viewer()
        let page = try await client.requestPage(viewer: viewer, all: true, offset: 100)
        #expect(page.results.map(\.id) == [101])
        #expect(page.pageInfo?.results == 101)
        let sent = await transport.requests
        let query = URLComponents(url: try #require(sent.last?.url), resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.contains(URLQueryItem(name: "skip", value: "100")) == true)
        #expect(query?.contains(where: { $0.name == "requestedBy" }) == false)
    }

    @Test("rejects all requests without manager permission")
    func allRequestsPermission() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":7,"permissions":4}"#.utf8)),
        ])
        let client = SeerrClient(transport: transport, tokens: InMemoryTokenStore(token: "session"))
        let viewer = try await client.viewer()
        do {
            _ = try await client.requestPage(viewer: viewer, all: true)
            Issue.record("Expected manager permission to be required")
        } catch SeerrFailure.rejected(status: 403, message: _) {
            #expect(await transport.requests.count == 1)
        }
    }

    @Test("edits a pending TV request while retaining its service settings")
    func updateRequest() async throws {
        let fixture = Data(#"{"id":7,"status":1,"type":"tv","serverId":0,"profileId":3,"rootFolder":"/tv","languageProfileId":2,"tags":[4],"seasons":[{"seasonNumber":1}]}"#.utf8)
        let request = try JSONDecoder().decode(SeerrRequest.self, from: fixture)
        let transport = SeerrStubTransport(responses: [.init(statusCode: 200, headers: [:], data: fixture)])
        let client = SeerrClient(transport: transport, tokens: InMemoryTokenStore(token: "session"))
        _ = try await client.updateRequest(request, profileID: 5, seasons: [1, 2])
        let sent = await transport.requests
        #expect(sent.first?.httpMethod == "PUT")
        #expect(sent.first?.url?.path == "/api/v1/request/7")
        let data = try #require(sent.first?.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["serverId"] as? Int == 0)
        #expect(body["rootFolder"] as? String == "/tv")
        #expect(body["languageProfileId"] as? Int == 2)
        #expect(body["tags"] as? [Int] == [4])
        #expect(body["profileId"] as? Int == 5)
        #expect(body["seasons"] as? [Int] == [1, 2])
    }

    @Test("uses distinct endpoints for request, record and file removal")
    func removalEndpoints() async throws {
        let transport = SeerrStubTransport(responses: Array(repeating: .init(statusCode: 204, headers: [:], data: Data()), count: 4))
        let client = SeerrClient(transport: transport, tokens: InMemoryTokenStore(token: "session"))
        try await client.deleteRequest(id: 9)
        try await client.clearMediaRecord(id: 12)
        try await client.removeMediaFiles(id: 13, is4k: true)
        try await client.removeMediaFiles(id: 14, is4k: false)
        let sent = await transport.requests
        #expect(sent.map(\.httpMethod) == Array(repeating: "DELETE", count: 4))
        #expect(sent.compactMap { $0.url?.path } == [
            "/api/v1/request/9", "/api/v1/media/12", "/api/v1/media/13/file", "/api/v1/media/14/file",
        ])
        #expect(sent[2].url?.query == "is4k=true")
        #expect(sent[3].url?.query == "is4k=false")
    }

    @Test("preserves the session when Seerr denies request deletion")
    func deniedDeletion() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 401, headers: [:], data: Data(#"{"message":"You do not have permission to delete this request."}"#.utf8)),
        ])
        let tokens = InMemoryTokenStore(token: "session")
        let client = SeerrClient(transport: transport, tokens: tokens)
        do {
            try await client.deleteRequest(id: 10)
            Issue.record("Expected Seerr to deny deletion")
        } catch {
            #expect(error == .rejected(status: 401, message: "You do not have permission to delete this request."))
        }
        #expect(await tokens.token() == "session")
    }

    @Test("checks a Media Services connection over HTTP")
    func checksHTTPMediaServiceConnection() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"appName":"Sonarr"}"#.utf8)),
        ])
        let client = try ArrClient(
            kind: .sonarr, url: "http://192.168.1.10:8989/sonarr", apiKey: "fixture", transport: transport
        )

        try await client.checkConnection()

        let requests = await transport.requests
        let request = try #require(requests.first)
        #expect(request.url?.absoluteString == "http://192.168.1.10:8989/sonarr/api/v3/system/status")
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "fixture")
    }

    @Test("preserves Sonarr fields and searches the newly monitored season")
    func saveSonarrSeasons() async throws {
        let fixture = Data(#"{"id":5,"tvdbId":23,"qualityProfileId":3,"path":"/tv/Example","seasons":[{"seasonNumber":1,"monitored":true},{"seasonNumber":2,"monitored":false}]}"#.utf8)
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: fixture),
            .init(statusCode: 200, headers: [:], data: fixture),
            .init(statusCode: 400, headers: [:], data: Data()),
            .init(statusCode: 201, headers: [:], data: Data()),
        ])
        let title = try JSONDecoder().decode(ArrClient.Title.self, from: fixture)
        let client = try ArrClient(kind: .sonarr, url: "https://sonarr.test/sonarr", apiKey: "fixture", transport: transport)
        let searches = try await client.save(title, profileID: 3, monitored: [2])
        #expect(searches == [.season(series: 5, season: 2)])
        let search = try #require(searches.first)
        do {
            try await client.search(search)
            Issue.record("Expected Sonarr to reject the first search")
        } catch ArrFailure.http(400) {
            try await client.search(search)
        }
        let sent = await transport.requests
        #expect(sent.compactMap { $0.url?.path } == [
            "/sonarr/api/v3/series/5", "/sonarr/api/v3/series/5", "/sonarr/api/v3/command", "/sonarr/api/v3/command",
        ])
        let payload = try #require(sent[1].httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(body["path"] as? String == "/tv/Example")
        let seasons = try #require(body["seasons"] as? [[String: Any]])
        #expect(seasons.map { $0["monitored"] as? Bool } == [false, true])
    }

    @Test("rejects a mismatched catalog ID before editing a Radarr movie")
    func validatesRadarrIdentity() async throws {
        let transport = SeerrStubTransport(responses: [
            .init(statusCode: 200, headers: [:], data: Data(#"{"id":5,"tmdbId":22,"qualityProfileId":3}"#.utf8)),
        ])
        let client = try ArrClient(kind: .radarr, url: "https://radarr.test", apiKey: "fixture", transport: transport)
        do {
            _ = try await client.title(externalID: 5, catalogID: 23)
            Issue.record("Expected a mismatched movie to be rejected")
        } catch ArrFailure.titleUnavailable {
            let sent = await transport.requests
            #expect(sent.compactMap(\.httpMethod) == ["GET"])
        }
    }
}
