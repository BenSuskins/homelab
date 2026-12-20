import Foundation
import Testing
import HomelabCore
@testable import HomelabMenuBarCore

@Suite("Prometheus decoding")
struct PrometheusDecodingTests {
    /// The decoding is exercised through a stubbed `URLProtocol` rather than a
    /// faked client, because the awkward part is the wire format itself: a
    /// sample is `[<unix seconds>, "<value as a string>"]`, a heterogeneous
    /// array that no synthesised `Decodable` will handle.
    ///
    /// No `.serialized` trait: each stub owns a host, so nothing is shared for
    /// a parallel test to trample.
    private func client(responding body: String, status: Int = 200) -> PrometheusClient {
        let stub = StubURLProtocol.stub(body: body, status: status)
        return PrometheusClient(baseURL: stub.url, session: stub.session)
    }

    @Test("decodes a vector, including the string-encoded value")
    func decodesVector() async throws {
        let samples = try await client(responding: HealthSamples.gatusResults)
            .instantQuery("gatus_results_endpoint_success")

        #expect(samples.count == 3)
        #expect(samples[0]["name"] == "plex")
        #expect(samples[0].value == 1)
        #expect(samples[1].value == 0)
    }

    @Test("reports a rejected query rather than returning nothing")
    func reportsQueryError() async {
        await #expect(throws: HealthFailure.self) {
            try await client(responding: HealthSamples.prometheusError).instantQuery("nonsense{")
        }
    }

    @Test("an unreachable Prometheus is its own failure, not a generic one")
    func unreachableIsDistinct() async {
        let stub = StubURLProtocol.failing()
        let client = PrometheusClient(baseURL: stub.url, session: stub.session)

        do {
            _ = try await client.instantQuery("up")
            Issue.record("Expected a failure")
        } catch {
            // Off the tailnet is the expected state of a phone, so it must be
            // distinguishable from Prometheus being broken.
            guard case .unreachable = error else {
                Issue.record("Expected .unreachable, got \(error)")
                return
            }
            #expect(error.displayMessage == "Not connected to the tailnet")
        }
    }

    @Test("a non-2xx status is a rejected query, not an unreachable host")
    func httpErrorIsNotUnreachable() async {
        do {
            _ = try await client(responding: "{}", status: 422).instantQuery("up")
            Issue.record("Expected a failure")
        } catch {
            guard case .queryRejected = error else {
                Issue.record("Expected .queryRejected, got \(error)")
                return
            }
        }
    }
}

@Suite("Health snapshot")
struct HealthSnapshotTests {
    @Test("counts what is down and groups the rest by Host Label")
    func groupsByHost() {
        let snapshot = HealthSnapshot(services: [
            ServiceHealth(name: "sonarr", host: "Media", isUp: false),
            ServiceHealth(name: "plex", host: "Media", isUp: true),
            ServiceHealth(name: "grafana", host: "Monitoring", isUp: true),
        ])

        #expect(snapshot.downCount == 1)
        #expect(snapshot.serviceCountLabel == "2/3")
        #expect(snapshot.servicesByHost.map(\.host) == ["Media", "Monitoring"])
        #expect(snapshot.servicesByHost[0].services.map(\.name) == ["plex", "sonarr"])
    }

    @Test("an empty service query stays distinct from a failing endpoint")
    @MainActor
    func emptyServiceQuery() async {
        let stub = StubURLProtocol.stub(body: """
        {"status":"success","data":{"resultType":"vector","result":[
          {"metric":{"__name__":"up","job":"gatus","name":"target-label"},"value":[1720000000,"0"]}
        ]}}
        """)
        let monitor = HealthMonitor(provider: DesktopHealth(client: PrometheusClient(baseURL: stub.url, session: stub.session)))
        await monitor.refresh()

        #expect(monitor.failure == nil)
        #expect(monitor.snapshot.services.isEmpty)
        #expect(monitor.snapshot.serviceCountLabel == "—")
        #expect(monitor.snapshot.serviceReadIssue == .scrapeFailed)
    }

    @Test("reports missing targets separately from a successful scrape without service results")
    func diagnosesEmptyServiceResults() {
        #expect(DesktopHealth.serviceReadIssue(from: []) == .targetMissing)
        let scrape = PrometheusSample(labels: ["__name__": "up", "job": "gatus"], value: 1)
        #expect(DesktopHealth.serviceReadIssue(from: [scrape]) == .noEndpointReadings)
        #expect(HealthQuery.serviceReadings == #"gatus_results_endpoint_success or up{job="gatus"}"#)
    }

    @Test("combines three separate queries into one row per host")
    func combinesHostMetrics() {
        let hosts = DesktopHealth.combine(
            load: [
                PrometheusSample(labels: ["host": "Media"], value: 1.5),
                PrometheusSample(labels: ["host": "Docker"], value: 0.2),
            ],
            memory: [PrometheusSample(labels: ["host": "Media"], value: 0.61)],
            disk: [PrometheusSample(labels: ["host": "Monitoring"], value: 0.44)]
        )

        #expect(hosts.map(\.host) == ["Docker", "Media", "Monitoring"])
        #expect(hosts[1].load1 == 1.5)
        #expect(hosts[1].memoryUsedFraction == 0.61)
        // A host present in one query and absent from another still gets a row,
        // with the missing number left nil rather than defaulted to zero.
        #expect(hosts[1].rootDiskUsedFraction == nil)
        #expect(hosts[0].memoryUsedFraction == nil)
    }

    @Test("drops samples with no Host Label rather than inventing one")
    func ignoresUnlabelledSamples() {
        // `host` is the only label that identifies a host. A series without
        // one cannot be attributed, and `instance` is not a substitute.
        let hosts = DesktopHealth.combine(
            load: [PrometheusSample(labels: ["instance": "192.168.0.201:12345"], value: 9)],
            memory: [],
            disk: []
        )

        #expect(hosts.isEmpty)
    }

    @Test("treats NaN as missing rather than as a reading of zero")
    func ignoresNaN() {
        let hosts = DesktopHealth.combine(
            load: [PrometheusSample(labels: ["host": "Media"], value: .nan)],
            memory: [PrometheusSample(labels: ["host": "Media"], value: 0.5)],
            disk: []
        )

        #expect(hosts.count == 1)
        #expect(hosts[0].load1 == nil)
        #expect(hosts[0].memoryUsedFraction == 0.5)
    }
}

/// A `URLProtocol` that answers every request from a canned string.
///
/// Each stub mints a host of its own and registers its response under it, so
/// two suites running at the same time cannot answer each other's requests.
/// It held one static response until there was a second Prometheus suite, at
/// which point `.serialized` stopped being enough: that trait orders the tests
/// *within* a suite, and the suites themselves still ran in parallel.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Stubbed {
        let url: URL
        let session: URLSession
    }

    private struct Response {
        let body: String
        let status: Int
        let shouldFail: Bool
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var responses: [String: Response] = [:]

    static func stub(body: String, status: Int = 200) -> Stubbed {
        register(Response(body: body, status: status, shouldFail: false))
    }

    static func failing() -> Stubbed {
        register(Response(body: "", status: 0, shouldFail: true))
    }

    private static func register(_ response: Response) -> Stubbed {
        let host = "stub-\(UUID().uuidString.lowercased()).test"
        lock.withLock { responses[host] = response }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]

        return Stubbed(
            url: URL(string: "http://\(host):9090")!,
            session: URLSession(configuration: configuration)
        )
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let host = request.url?.host ?? ""
        guard let response = Self.lock.withLock({ Self.responses[host] }) else {
            // An unregistered host is a test wiring mistake, not a network
            // condition, so it fails loudly rather than looking like an outage.
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        if response.shouldFail {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }

        let http = HTTPURLResponse(
            url: request.url!,
            statusCode: response.status,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
@Suite("Prometheus range queries")
struct PrometheusRangeTests {
    private func client(responding body: String, status: Int = 200) -> PrometheusClient {
        let stub = StubURLProtocol.stub(body: body, status: status)
        return PrometheusClient(baseURL: stub.url, session: stub.session)
    }

    @Test("decodes a matrix into one series per label set")
    func decodesMatrix() async throws {
        let series = try await client(responding: HealthSamples.nodeLoadMatrix)
            .rangeQuery("node_load1", window: .hour)

        #expect(series.count == 2)
        #expect(series[0].host == "Media")
        #expect(series[1].host == "Docker")
    }

    @Test("treats a NaN mid-line as a gap, not as a reading of zero")
    func dropsNaNPoints() async throws {
        let series = try await client(responding: HealthSamples.nodeLoadMatrix)
            .rangeQuery("node_load1", window: .hour)

        // Four samples arrive, one of them "NaN". A zero there would draw as a
        // cliff on the chart and read as a real measurement.
        #expect(series[0].points.count == 3)
        #expect(series[0].points.map(\.value) == [0.4, 1.2, 0.8])
        #expect(series[0].latest == 0.8)
        #expect(series[0].peak == 1.2)
    }

    @Test("the last point is what a tile shows")
    func exposesSummaries() async throws {
        let series = try await client(responding: HealthSamples.nodeLoadMatrix)
            .rangeQuery("node_load1", window: .hour)

        #expect(series[1].latest == 3.5)
        #expect(series[1].mean == 3.0)
        // First 2.5, last 3.5 — up 40% across the window.
        let trend = try #require(series[1].trend)
        #expect(abs(trend - 0.4) < 0.0001)
    }

    @Test("a rejected range query fails like any other query")
    func reportsQueryError() async {
        await #expect(throws: HealthFailure.self) {
            try await client(responding: HealthSamples.prometheusError)
                .rangeQuery("nonsense{", window: .hour)
        }
    }

    @Test("an instant query still decodes a vector after the shared refactor")
    func vectorStillDecodes() async throws {
        let samples = try await client(responding: HealthSamples.gatusResults)
            .instantQuery(HealthQuery.serviceSuccess)

        #expect(samples.count == 3)
        #expect(samples[1].value == 0)
    }
}

extension HealthSnapshotTests {
    @Test("maps Gatus labels onto the Host Label, never instance")
    func mapsGatusGroups() {
        let services = DesktopHealth.services(from: [
            PrometheusSample(labels: ["name": "plex", "group": "Media"], value: 1),
            PrometheusSample(labels: ["name": "sonarr", "group": "Media"], value: 0),
            // No `name` label: not a service, so not a row.
            PrometheusSample(labels: ["group": "Media"], value: 1),
        ])

        #expect(services.map(\.name) == ["plex", "sonarr"])
        #expect(services[0].host == "Media")
        #expect(services[1].isUp == false)
    }
}


private enum HealthSamples {
    static let gatusResults = """
    {
      "status": "success",
      "data": {
        "resultType": "vector",
        "result": [
          {
            "metric": {
              "__name__": "gatus_results_endpoint_success",
              "key": "media_plex",
              "group": "Media",
              "name": "plex"
            },
            "value": [1757779200, "1"]
          },
          {
            "metric": {
              "__name__": "gatus_results_endpoint_success",
              "key": "media_sonarr",
              "group": "Media",
              "name": "sonarr"
            },
            "value": [1757779200, "0"]
          },
          {
            "metric": {
              "__name__": "gatus_results_endpoint_success",
              "key": "monitoring_grafana",
              "group": "Monitoring",
              "name": "grafana"
            },
            "value": [1757779200, "1"]
          }
        ]
      }
    }
    """

    static let prometheusError = """
    { "status": "error", "errorType": "bad_data", "error": "parse error at char 1" }
    """

    static let nodeLoadMatrix = """
    {
      "status": "success",
      "data": {
        "resultType": "matrix",
        "result": [
          {
            "metric": { "__name__": "node_load1", "host": "Media", "instance": "192.168.0.201:12345" },
            "values": [
              [1757779200, "0.4"],
              [1757779260, "NaN"],
              [1757779320, "1.2"],
              [1757779380, "0.8"]
            ]
          },
          {
            "metric": { "__name__": "node_load1", "host": "Docker" },
            "values": [
              [1757779200, "2.5"],
              [1757779320, "3.5"]
            ]
          }
        ]
      }
    }
    """
}
