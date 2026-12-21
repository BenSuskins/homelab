import Foundation
import HomelabCore

public enum HealthQuery {
    public static func cpuBusyFraction(rate interval: String) -> String {
        "1 - avg by (host) (rate(node_cpu_seconds_total{mode=\"idle\"}[\(interval)]))"
    }

    public static let memoryUsedFraction =
        "1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)"

    public static let rootDiskUsedFraction = """
    1 - (node_filesystem_avail_bytes{mountpoint="/"} \
    / node_filesystem_size_bytes{mountpoint="/"})
    """

    public static let load1 = "node_load1"

    /// Gatus exports one series per endpoint. Keep this metric aligned with the
    /// `gatus-endpoint-down` alert rule.
    public static let serviceSuccess = "gatus_results_endpoint_success"
    static let serviceReadings = #"\#(serviceSuccess) or up{job="gatus"}"#

    /// How many endpoints were failing at each moment — the one line that says
    /// whether this is a blip or a bad afternoon.
    public static let servicesDown = "sum(1 - \(serviceSuccess))"

    /// Availability across every endpoint, as a fraction.
    public static let serviceAvailability = "avg(\(serviceSuccess))"

    public static func networkBytes(rate interval: String) -> String {
        "sum by (host) (rate(node_network_receive_bytes_total{device!~\"lo|veth.*|docker.*|br-.*\"}[\(interval)]))"
    }
}

public struct DesktopHealth: HealthProviding {
    private let client: PrometheusClient

    public init(client: PrometheusClient = PrometheusClient()) {
        self.client = client
    }

    public func dashboard(_ window: MetricWindow) async throws -> HealthDashboard {
        let samples = try await client.instantQuery(HealthQuery.serviceReadings)
        let services = Self.services(from: samples)
        let history = try await fetchHistory(window: window)
        let snapshot = HealthSnapshot(
            services: services, hosts: history.currentHosts, lastRefreshedAt: Date(),
            serviceReadIssue: services.isEmpty ? Self.serviceReadIssue(from: samples) : nil
        )
        return HealthDashboard(snapshot: snapshot, history: history)
    }

    nonisolated static func serviceReadIssue(from samples: [PrometheusSample]) -> ServiceReadIssue {
        let targets = samples.filter { $0["__name__"] == "up" }
        if targets.isEmpty { return .targetMissing }
        if targets.contains(where: { $0.value == 1 }) { return .noEndpointReadings }
        return .scrapeFailed
    }

    /// Sequential rather than `async let`: six concurrent queries against a
    /// single-node Prometheus over a tailnet buys nothing worth the typed-throws
    /// contortions, and a partial failure here should abandon the whole refresh
    /// rather than leave half a screen.
    private func fetchHistory(
        window: MetricWindow
    ) async throws(HealthFailure) -> HealthHistory {
        let now = Date()
        let cpu = try await client.rangeQuery(
            HealthQuery.cpuBusyFraction(rate: window.rateInterval),
            window: window,
            now: now
        )
        let memory = try await client.rangeQuery(
            HealthQuery.memoryUsedFraction, window: window, now: now
        )
        let disk = try await client.rangeQuery(
            HealthQuery.rootDiskUsedFraction, window: window, now: now
        )
        let load = try await client.rangeQuery(
            HealthQuery.load1, window: window, now: now
        )
        let down = try await client.rangeQuery(
            HealthQuery.servicesDown, window: window, now: now
        )

        return HealthHistory(
            window: window,
            cpu: cpu,
            memory: memory,
            disk: disk,
            load: load,
            servicesDown: down.first?.points ?? [],
            lastRefreshedAt: now
        )
    }

    /// `nonisolated` because it is a pure function of its argument — the class
    /// is `@MainActor` for its observable state, not for this.
    public nonisolated static func services(from samples: [PrometheusSample]) -> [ServiceHealth] {
        samples.compactMap { sample -> ServiceHealth? in
            guard sample["__name__"] != "up", let name = sample["name"],
                  sample.value == 0 || sample.value == 1 else { return nil }
            return ServiceHealth(
                name: name,
                // Gatus's `group` is the Service Entry's friendly_name, which
                // is the Host Label under another name.
                host: sample["group"] ?? "Unknown",
                isUp: sample.value == 1
            )
        }
        .sorted { ($0.host, $0.name) < ($1.host, $1.name) }
    }

    /// Host rows from three instant queries. Superseded on screen by
    /// `HealthHistory.currentHosts`, and kept because it is the pure statement
    /// of the host-label rule — a host is whatever carries a Host Label, a
    /// NaN is missing data rather than a reading of zero — and the tests that
    /// pin that rule down are cheaper to run against it than against a range
    /// query's wire format.
    nonisolated static func combine(
        load: [PrometheusSample],
        memory: [PrometheusSample],
        disk: [PrometheusSample],
        cpu: [PrometheusSample] = []
    ) -> [HostHealth] {
        func byHost(_ samples: [PrometheusSample]) -> [String: Double] {
            var result: [String: Double] = [:]
            for sample in samples {
                guard let host = sample["host"], !sample.value.isNaN else { continue }
                result[host] = sample.value
            }
            return result
        }

        let loads = byHost(load)
        let memories = byHost(memory)
        let disks = byHost(disk)
        let cpus = byHost(cpu)

        let hosts = Set(loads.keys)
            .union(memories.keys)
            .union(disks.keys)
            .union(cpus.keys)

        return hosts.sorted().map { host in
            HostHealth(
                host: host,
                load1: loads[host],
                memoryUsedFraction: memories[host],
                rootDiskUsedFraction: disks[host],
                cpuUsedFraction: cpus[host]
            )
        }
    }
}
