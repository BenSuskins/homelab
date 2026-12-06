import Foundation

/// In-memory service responses for previews, tests and the demo session.
public actor DemoGitHubTransport: GitHubTransport {
    private var merged = false
    private var runID = 100
    public init() {}
    public func send(_ request: GitHubRequest) async throws(GitHubFailure) -> Data {
        let json: String
        switch request.body {
        case .graphQL:
            let nodes = merged ? "[]" : """
            [{"number":42,"title":"Update service images","author":{"login":"renovate"},"isDraft":false,"mergeable":"MERGEABLE","createdAt":"2026-01-01T12:00:00Z","url":"https://example.com/pull/42"}]
            """
            json = "{\"data\":{\"repository\":{\"pullRequests\":{\"nodes\":\(nodes)}}}}"
        case .rest(let method, let path, _):
            if method != .get {
                if path.contains("merge") { merged = true }
                else { runID += 1 }
                json = "{}"
            } else if path == "user" {
                json = "{\"login\":\"demo\",\"name\":\"Demo\"}"
            } else if path.contains("/pulls/") {
                json = "{\"body\":\"Example changes for the demo.\",\"base\":{\"ref\":\"main\"}}"
            } else {
                json = "{\"workflow_runs\":[{\"id\":\(runID),\"status\":\"completed\",\"conclusion\":\"success\",\"html_url\":\"https://example.com/run\",\"run_started_at\":\"2026-01-01T12:00:00Z\",\"updated_at\":\"2026-01-01T12:04:00Z\"}]}"
            }
        }
        return Data(json.utf8)
    }
}

public struct DemoPrometheusTransport: PrometheusHTTPTransport {
    public init() {}
    public func data(from url: URL) async throws -> (Data, URLResponse) {
        let now = Int(Date().timeIntervalSince1970)
        let json: String
        if url.path.hasSuffix("query_range") {
            json = "{\"status\":\"success\",\"data\":{\"resultType\":\"matrix\",\"result\":[{\"metric\":{\"host\":\"Media\"},\"values\":[[\(now - 3600),\"0.3\"],[\(now),\"0.5\"]]},{\"metric\":{\"host\":\"Docker\"},\"values\":[[\(now - 3600),\"0.2\"],[\(now),\"0.4\"]]}]}}"
        } else {
            json = "{\"status\":\"success\",\"data\":{\"resultType\":\"vector\",\"result\":[{\"metric\":{\"name\":\"plex\",\"group\":\"Media\"},\"value\":[\(now),\"1\"]},{\"metric\":{\"name\":\"grafana\",\"group\":\"Docker\"},\"value\":[\(now),\"1\"]}]}}"
        }
        return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

public struct DemoLokiTransport: LokiHTTPTransport {
    public init() {}
    public func data(from url: URL) async throws -> (Data, URLResponse) {
        let json: String
        if url.path.contains("/label/") {
            json = url.path.contains("container") ? "{\"status\":\"success\",\"data\":[\"plex\",\"grafana\"]}" : "{\"status\":\"success\",\"data\":[\"Media\",\"Docker\"]}"
        } else {
            let stamp = Int64(Date().timeIntervalSince1970 * 1_000_000_000)
            json = "{\"status\":\"success\",\"data\":{\"resultType\":\"streams\",\"result\":[{\"stream\":{\"host\":\"Media\",\"container\":\"plex\"},\"values\":[[\"\(stamp)\",\"level=info msg=Ready\"]]}]}}"
        }
        return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    public func tail(from url: URL) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

public struct DemoSeerrTransport: SeerrHTTPTransport {
    public init() {}
    public func send(_ request: URLRequest) async throws -> SeerrHTTPResponse {
        let path = request.url?.path ?? ""
        let json: String
        if path.hasSuffix("auth/me") { json = "{\"id\":1}" }
        else if path.hasSuffix("request") { json = "{\"results\":[{\"id\":1,\"status\":2,\"media\":{\"tmdbId\":1,\"mediaType\":\"movie\",\"title\":\"Example film\",\"status\":3}}]}" }
        else if path.hasSuffix("discover/movies") {
            json = #"{"results":[{"id":1,"title":"Example film","releaseDate":"2025-04-12"},{"id":2,"title":"Night Train","releaseDate":"2024-08-19"}]}"#
        } else if path.hasSuffix("discover/tv") {
            json = #"{"results":[{"id":3,"name":"Example series","firstAirDate":"2025-06-01"},{"id":4,"name":"Field Notes","firstAirDate":"2026-02-05"}]}"#
        } else if path.hasSuffix("discover/trending") {
            let mediaType = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "mediaType" })?.value
            json = mediaType == "tv"
                ? #"{"totalPages":1,"results":[{"id":3,"mediaType":"tv","name":"Example series"}]}"#
                : #"{"totalPages":1,"results":[{"id":1,"mediaType":"movie","title":"Example film"}]}"#
        } else if path.hasSuffix("discover/movies/upcoming") {
            json = #"{"totalPages":1,"results":[{"id":2,"title":"Night Train","releaseDate":"2026-12-20"}]}"#
        } else if path.hasSuffix("discover/tv/upcoming") {
            json = #"{"totalPages":1,"results":[{"id":4,"name":"Field Notes","firstAirDate":"2026-12-20"}]}"#
        } else if path.hasSuffix("discover/genreslider/movie") || path.hasSuffix("discover/genreslider/tv") {
            json = #"[{"id":878,"name":"Science Fiction","backdrops":["/sample-backdrop.jpg"]},{"id":18,"name":"Drama","backdrops":["/sample-drama.jpg"]}]"#
        } else if path.contains("discover/movies/genre/") || path.contains("discover/tv/genre/") {
            json = #"{"totalPages":1,"results":[{"id":2,"title":"Night Train","releaseDate":"2024-08-19"}]}"#
        } else if path.hasSuffix("movie/2") {
            json = #"{"id":2,"title":"Night Train","overview":"A sample film."}"#
        } else if path.hasSuffix("tv/3") {
            json = #"{"id":3,"name":"Example series","overview":"A sample series.","seasons":[{"seasonNumber":1}]}"#
        } else if path.hasSuffix("tv/4") {
            json = #"{"id":4,"name":"Field Notes","overview":"A sample series.","seasons":[{"seasonNumber":1}]}"#
        }
        else if path.hasSuffix("search") { json = "{\"results\":[{\"id\":1,\"mediaType\":\"movie\",\"title\":\"Example film\",\"overview\":\"A sample title.\"}]}" }
        else { json = "{\"id\":1,\"title\":\"Example film\",\"overview\":\"A sample title.\"}" }
        return SeerrHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
    }
}
