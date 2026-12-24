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

struct DemoMonitoring: HealthProviding, LogsProviding {
    func dashboard(_ window: MetricWindow) async throws -> HealthDashboard {
        let now = Date()
        let lines = ["Media", "Docker"].map { host in
            MetricSeries(labels: ["host": host], points: [
                .init(date: now.addingTimeInterval(-3600), value: 0.3), .init(date: now, value: 0.5)
            ])
        }
        let history = HealthHistory(window: window, cpu: lines, memory: lines, disk: lines, load: lines,
                                    servicesDown: lines[0].points, lastRefreshedAt: now)
        let services = [ServiceHealth(name: "plex", host: "Media", isUp: true),
                        ServiceHealth(name: "grafana", host: "Docker", isUp: true)]
        return HealthDashboard(snapshot: HealthSnapshot(services: services, hosts: history.currentHosts,
                                                        lastRefreshedAt: now), history: history)
    }

    func logs(_ filters: LogFilters, seconds: Int) async throws -> LogSnapshot {
        let entry = LokiLogEntry(timestamp: Date(), labels: ["host": "Media", "container": "plex"], line: "level=info msg=Ready")
        return LogSnapshot(entries: [entry], hosts: ["Media", "Docker"], containers: ["plex", "grafana"], lastRefreshedAt: Date())
    }

    func live(_ filters: LogFilters) -> AsyncThrowingStream<LokiLogEntry, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

public struct DemoEvents: HomeEventProviding {
    public init() {}

    public func events(before cursor: String?) async throws -> HomeEventPage {
        let now = Date()
        return HomeEventPage(events: [
            HomeEvent(id: "3", time: now.addingTimeInterval(-1_800), symbol: "shippingbox", title: "Update Homelab",
                      detail: "Update service images",
                      status: AddonComponent(symbol: "checkmark.circle.fill", label: "Passed", detail: nil, tone: "positive")),
            HomeEvent(id: "2", time: now.addingTimeInterval(-7_200), symbol: "play.rectangle", title: "Example film (2026)",
                      detail: "Movie · requested by Alex",
                      status: AddonComponent(symbol: "checkmark", label: "Available", detail: nil, tone: "positive")),
            HomeEvent(id: "1", time: now.addingTimeInterval(-9_000), symbol: "plus.rectangle.on.rectangle",
                      title: "Example film (2026)", detail: "Movie · requested by Alex",
                      status: AddonComponent(symbol: "clock", label: "Requested", detail: nil, tone: "accent")),
        ], next: nil)
    }
}

public struct DemoMediaTransport: ServerTransport {
    public static let discovery: [MediaRow] = [
        MediaRow(source: "popular", kind: .movie, title: "Popular movies"),
        MediaRow(source: "popular", kind: .tv, title: "Popular TV shows"),
        MediaRow(source: "trending", kind: .movie, title: "Trending movies"),
        MediaRow(source: "trending", kind: .tv, title: "Trending TV shows"),
        MediaRow(source: "upcoming", kind: .movie, title: "Upcoming movies"),
        MediaRow(source: "upcoming", kind: .tv, title: "Upcoming TV shows"),
        MediaRow(source: "genres", kind: .movie, title: "Movie genres"),
        MediaRow(source: "genres", kind: .tv, title: "TV genres"),
    ]

    public init() {}
    private func presentationJSON(path: String) async throws -> String {
        guard let detailsURL = URL(string: path.replacingOccurrences(of: "/presentation/", with: "/")) else {
            throw URLError(.badURL)
        }
        let details = try await send(URLRequest(url: detailsURL))
        return """
        {"details":\(String(decoding: details.data, as: UTF8.self)),"requested":[],"remaining":[],"editSeasons":[],
         "seasonHeading":"Requested seasons","profiles":[],"quality":"","defaultLabel":"Service default",
         "requestLabel":"Request title","more":false,"edit":false,"deleteRequest":false,"summary":"Demo"}
        """
    }

    public func send(_ request: URLRequest) async throws -> ServerResponse {
        let path = request.url?.path ?? ""
        let json: String
        if path.contains("/presentation/") {
            json = try await presentationJSON(path: path)
        } else if let discovery = discoveryJSON(for: request, path: path) {
            json = discovery
        } else if path.hasSuffix("request") { json = "{\"viewer\":{\"canManageRequests\":false},\"summary\":\"1 processing\",\"nextOffset\":1,\"hasMore\":false,\"results\":[{\"id\":1,\"status\":2,\"category\":\"processing\",\"media\":{\"tmdbId\":1,\"mediaType\":\"movie\",\"title\":\"Example film\",\"status\":3}}]}" }
        else if path.hasSuffix("discover/tv/upcoming") {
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
        return ServerResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
    }

    private func discoveryJSON(for request: URLRequest, path: String) -> String? {
        if path.hasSuffix("discover/movies/upcoming") {
            return #"{"totalPages":1,"results":[{"id":2,"title":"Night Train","releaseDate":"2026-12-20"}]}"#
        }
        if path.hasSuffix("discover/movies") {
            return #"{"results":[{"id":1,"title":"Example film","releaseDate":"2025-04-12"},{"id":2,"title":"Night Train","releaseDate":"2024-08-19"}]}"#
        }
        if path.hasSuffix("discover/tv") {
            return #"{"results":[{"id":3,"name":"Example series","firstAirDate":"2025-06-01"},{"id":4,"name":"Field Notes","firstAirDate":"2026-02-05"}]}"#
        }
        guard path.hasSuffix("discover/trending"), let url = request.url else { return nil }
        let mediaType = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "mediaType" })?.value
        return mediaType == "tv"
            ? #"{"totalPages":1,"results":[{"id":3,"mediaType":"tv","name":"Example series"}]}"#
            : #"{"totalPages":1,"results":[{"id":1,"mediaType":"movie","title":"Example film"}]}"#
    }
}
