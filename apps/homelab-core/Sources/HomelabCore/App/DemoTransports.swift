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

struct DemoMonitoring: HealthProviding {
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
}

public struct DemoHomeTransport: ServerTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> ServerResponse {
        let tiles = [("Hosts", "2/2", "Healthy", "server.rack", "hosts", "health"),
                     ("Services", "2/2", "All up", "square.stack.3d.up", "services", "health"),
                     ("Pull requests", "1", "1 ready", "arrow.trianglehead.pull", "pulls", "deployments")]
            .map { title, value, detail, symbol, tone, place in
                """
                {"title":"\(title)","value":"\(value)","detail":"\(detail)","symbol":"\(symbol)","tone":"\(tone)",
                 "opens":"homelab://\(place)"}
                """
            }.joined(separator: ",")
        let page = """
        {"wait":300,"updated":\(Int(Date().timeIntervalSince1970)),"tiles":[\(tiles)],
         "overview":{"title":"All systems healthy","tone":"positive","notes":[]}}
        """
        return ServerResponse(statusCode: 200, headers: [:], data: Data(page.utf8))
    }
}

public struct DemoHealthTransport: ServerTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> ServerResponse {
        let path = request.url?.path ?? ""
        let range = request.url?.query?.replacingOccurrences(of: "window=", with: "") ?? "sixHours"
        let page = path.hasPrefix("/health/hosts/") ? host(request.url?.lastPathComponent ?? "") : overview(range)
        return ServerResponse(statusCode: 200, headers: [:], data: Data(page.utf8))
    }

    private var now: Int { Int(Date().timeIntervalSince1970) }

    private var points: String {
        #"[{"date":\#(now - 3_600),"value":0.3},{"date":\#(now),"value":0.5}]"#
    }

    private func tile(_ title: String, _ value: String, _ symbol: String, _ tone: String, trend: Bool = false) -> String {
        let chart = trend ? #","trend":{"points":\#(points),"empty":"No history for this range"}"# : ""
        return #"{"title":"\#(title)","value":"\#(value)","symbol":"\#(symbol)","tone":"\#(tone)"\#(chart)}"#
    }

    private func overview(_ range: String) -> String {
        let options = [("hour", "1h"), ("sixHours", "6h"), ("day", "24h"), ("week", "7d")]
            .map { #"{"value":"\#($0)","label":"\#($1)"}"# }.joined(separator: ",")
        let tiles = [tile("Services up", "2/2", "square.stack.3d.up", "services"),
                     tile("Hosts reporting", "2/2", "server.rack", "hosts"),
                     tile("Peak memory", "50%", "memorychip", "memory"),
                     tile("Peak disk", "50%", "internaldrive", "disk")].joined(separator: ",")
        let rows = ["Docker", "Media"].map {
            #"{"name":"\#($0)","detail":"CPU 50% · Memory 50%","status":{"label":"Healthy","tone":"positive"},"trend":\#(points)}"#
        }.joined(separator: ",")
        return """
        {"range":{"name":"window","label":"Range","selected":"\(range)","options":[\(options)]},
         "updated":\(now),"tiles":[\(tiles)],"hosts":{"heading":"Hosts","rows":[\(rows)]}}
        """
    }

    private func host(_ name: String) -> String {
        let tiles = [tile("CPU", "50%", "cpu", "cpu", trend: true),
                     tile("Memory", "50%", "memorychip", "memory", trend: true),
                     tile("Disk", "50%", "internaldrive", "disk", trend: true),
                     tile("Load", "0.50", "gauge.with.dots.needle.50percent", "load", trend: true)].joined(separator: ",")
        let service = name == "Media" ? "plex" : "grafana"
        return """
        {"summary":{"title":"Host healthy","detail":"Reporting now","tone":"positive"},
         "history":{"heading":"Resource history","detail":"Current","tiles":[\(tiles)]},
         "services":{"heading":"Services","title":"\(name)","status":{"label":"All up","tone":"positive"},
           "rows":[{"name":"\(service)","status":{"label":"Up","tone":"positive"}}]}}
        """
    }
}

public struct DemoLogTransport: ServerTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> ServerResponse {
        ServerResponse(statusCode: 200, headers: [:], data: Data(page.utf8))
    }

    private var page: String {
        let ranges = [("hour", "1h"), ("sixHours", "6h"), ("day", "24h"), ("week", "7d")]
        return """
        {"detail":"2 containers · latest activity first","search":"Search message or container",
         "filters":[\(filter("host", "Host", [("", "All hosts"), ("Docker", "Docker"), ("Media", "Media")])),
                    \(filter("container", "Container", [("", "All containers"), ("grafana", "grafana"), ("plex", "plex")]))],
         "range":\(filter("window", "Range", ranges, selected: "day")),"heading":"Recent entries",
         "list":{"summary":"1 line","count":1,"rows":[\(row)],
           "levels":[{"value":"","label":"All","tone":"secondary","count":1,"selected":true,"disabled":false},
                     {"value":"info","label":"INFO","tone":"secondary","count":1,"selected":false,"disabled":false}]}}
        """
    }

    private func filter(
        _ name: String, _ label: String, _ options: [(String, String)], selected: String = ""
    ) -> String {
        let choices = options.map { #"{"value":"\#($0)","label":"\#($1)"}"# }.joined(separator: ",")
        return #"{"name":"\#(name)","label":"\#(label)","selected":"\#(selected)","options":[\#(choices)]}"#
    }

    private var row: String {
        let now = Date().timeIntervalSince1970
        return """
        {"id":"1","level":{"label":"INFO","tone":"secondary"},"source":"Media · plex","message":"Ready",
         "code":false,"written":\(now),"detail":{"note":"declared","shape":"logfmt","title":"plex",
           "isolate":{"label":"Only plex","name":"container","value":"plex"},"raw":"level=info msg=Ready",
           "readings":[{"label":"Host","value":"Media"},{"label":"Written","time":\(now)}],
           "tables":[{"heading":"Stream labels","rows":[{"key":"container","value":"plex"},{"key":"host","value":"Media"}]}]}}
        """
    }
}

/// Remembers what was started and merged, so that the buttons do something.
public actor DemoDeploymentTransport: ServerTransport {
    private var merged = false
    private var started: Set<String> = []

    public init() {}

    public func send(_ request: URLRequest) async throws -> ServerResponse {
        let path = request.url?.path ?? ""
        if request.httpMethod == "POST" {
            if path.hasSuffix("/merge") { merged = true } else { started.insert(path) }
            return ServerResponse(statusCode: 204, headers: [:], data: Data())
        }
        let page = path == "/deployments" ? board : pull
        return ServerResponse(statusCode: 200, headers: [:], data: Data(page.utf8))
    }

    private var board: String {
        let workflows = [("Update", "Ansible across all hosts"), ("Terraform", "Plan and apply all three roots"),
                         ("Clean", "Prune Docker and system files")].map { name, detail in
            let path = "deployments/workflows/\(name)/start"
            let status = started.contains("/" + path) ? "passed · just now · 4m 00s" : "passed · 2h ago · 4m 00s"
            return """
            {"title":"\(name)","detail":"\(detail)","status":"\(status)","tone":"positive","active":false,
             "url":"https://example.com/run","action":{"label":"Run","symbol":"play.fill","path":"\(path)"}}
            """
        }.joined(separator: ",")
        let row = """
        {"path":"deployments/pulls/42","name":"Pull request #42","title":"Update service images",
         "detail":"#42 · renovate · 1d ago","symbol":"arrow.trianglehead.pull",
         "status":{"label":"Ready","tone":"positive"},"action":\(merge)}
        """
        return """
        {"wait":300,"workflows":{"heading":"Workflows","summary":"3 available","rows":[\(workflows)]},"runs":[],
         "pulls":{"heading":"Pull requests","summary":"\(merged ? 0 : 1) open","rows":[\(merged ? "" : row)],
           "empty":{"title":"No open pull requests","message":"Nothing to merge.","symbol":"checkmark.circle"}}}
        """
    }

    private var merge: String {
        #"{"label":"Merge","symbol":"arrow.triangle.merge","path":"deployments/pulls/42/merge"}"#
    }

    private var pull: String {
        """
        {"title":"Update service images","detail":"#42 · renovate · 1d ago","target":"Target: main",
         "status":"\(merged ? "This pull request is no longer open." : "Ready to merge")",
         "action":\(merged ? "null" : merge),"body":"Example changes for the demo.","empty":"No description provided",
         "link":{"label":"Open on GitHub","symbol":"arrow.up.right","url":"https://example.com/pull/42"}}
        """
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
    public init() {}

    private static let rows = [("popular", "Popular"), ("trending", "Trending"), ("upcoming", "Upcoming")]

    private static let film = #"{"path":"media/titles/movie/1","title":"Example film","overview":"A sample title."}"#
    private static let train = #"{"path":"media/titles/movie/2","title":"Night Train","overview":"A sample film."}"#
    private static let series = #"{"path":"media/titles/tv/3","title":"Example series","overview":"A sample series."}"#
    private static let notes = #"{"path":"media/titles/tv/4","title":"Field Notes","overview":"A sample series."}"#
    private static let empty = #""empty":{"title":"No titles found","message":"Nothing here.","symbol":"film"}"#

    public func send(_ request: URLRequest) async throws -> ServerResponse {
        ServerResponse(statusCode: 200, headers: [:], data: Data(json(for: request.url?.path ?? "").utf8))
    }

    private func json(for path: String) -> String {
        if path.hasPrefix("/media/titles/") { return path.hasSuffix("/card") ? Self.film : title(path) }
        if path.hasPrefix("/media/genres/") {
            return path.split(separator: "/").count == 3 ? genres(path) : titles("Science Fiction", [Self.train])
        }
        if path.hasPrefix("/media/discover/") { return discovery(path) }
        switch path {
        case "/media/discover": return discover
        case "/media/requests": return requests
        case "/media/activity":
            return #"{"rows":[{"view":"media.requests","title":"Requests","detail":"1 on the way","symbol":"list.bullet","tone":"requests"}]}"#
        case "/media/search":
            return #"{"groups":[{"label":"All","titles":[\#(Self.film)],\#(Self.empty)}]}"#
        default: return "{}"
        }
    }

    private var discover: String {
        let sections = [("Movies", "movie", "movies"), ("TV shows", "tv", "TV shows")].map { label, kind, noun in
            let feeds = Self.rows.map { source, name in
                #"{"label":"\#(name)","title":"\#(name) \#(noun)","path":"media/discover/\#(source)/\#(kind)","genres":false}"#
            }
            let genres = #"{"label":"Genres","title":"Genres","path":"media/genres/\#(kind)","genres":true}"#
            let rows = (feeds + [genres]).joined(separator: ",")
            return #"{"label":"\#(label)","featured":"media/discover/popular/\#(kind)","rows":[\#(rows)]}"#
        }.joined(separator: ",")
        return """
        {"search":"Search movies and TV","suggestions":"media/discover/suggestions","heading":"Browse","sections":[\(sections)]}
        """
    }

    private func discovery(_ path: String) -> String {
        if path.hasSuffix("suggestions") { return #"{"title":"For you","titles":[],"shelves":[]}"# }
        return titles("Titles", path.hasSuffix("tv") ? [Self.series, Self.notes] : [Self.film, Self.train])
    }

    private func titles(_ title: String, _ titles: [String]) -> String {
        #"{"title":"\#(title)","titles":[\#(titles.joined(separator: ","))],\#(Self.empty)}"#
    }

    private func genres(_ path: String) -> String {
        let base = path.dropFirst()
        return #"{"title":"Genres","genres":[{"path":"\#(base)/878","title":"Science Fiction"},{"path":"\#(base)/18","title":"Drama"}]}"#
    }

    private func title(_ path: String) -> String {
        let name = ["2": "Night Train", "3": "Example series", "4": "Field Notes"][String(path.suffix(1))] ?? "Example film"
        return """
        {"path":"\(path.dropFirst())","title":"\(name)","overview":"A sample title.","summary":"Demo","cast":[],
         "request":{"title":"Request","button":"Request","path":"","quality":{"heading":"Quality","options":[]}}}
        """
    }

    private var requests: String {
        """
        {"title":"Requests","summary":{"count":"1","headline":"1 processing","detail":"1 processing","empty":false},
         "filters":[],"filtered":false,"sections":[{"heading":"On the way","requests":[
         {"id":1,"title":"Example film","detail":"12 min left","path":"media/titles/movie/1","card":"media/titles/movie/1/card",
          "status":{"symbol":"arrow.down","label":"Downloading","detail":"64% · 12 min left","tone":"accent","progress":0.64}}]}],\(Self.empty)}
        """
    }
}
