import Foundation
import Observation

/// Owns the health screen's data. Separate from `AppState` on purpose: GitHub
/// works from anywhere and Prometheus only works on the tailnet, so the two are
/// independent failure domains. Folding them together would let an unreachable
/// Prometheus put an error banner over a perfectly healthy runs list.
///
/// Host tiles read the last point of the same range query as their charts.
/// Current service checks and scrape status come from an instant query.
@MainActor
@Observable
public final class HealthMonitor {
    public private(set) var snapshot: HealthSnapshot = HealthSnapshot()
    public private(set) var history: HealthHistory = HealthHistory()
    public private(set) var isRefreshing = false
    /// A failed refresh leaves the last successful snapshot available for reference.
    public private(set) var failure: PrometheusFailure?

    /// How far back the charts look. Setting it does not fetch — the view calls
    /// `refresh()`. A change during a refresh loads the latest window before
    /// the refresh completes.
    public var window: MetricWindow = .sixHours

    private var refreshTask: Task<Void, Never>?
    private let client: PrometheusClient
    private let cache: HealthCache?

    public init(client: PrometheusClient = PrometheusClient(), cache: HealthCache? = nil) {
        self.client = client
        self.cache = cache
        if let cached = cache?.load() {
            snapshot = cached
        }
    }

    /// Whether to show "not connected to the tailnet" rather than an error:
    /// off-tailnet is the expected state of a phone, not a fault.
    public var isOffTailnet: Bool {
        if case .unreachable = failure { return true }
        return false
    }

    public func select(_ window: MetricWindow) async {
        guard window != self.window else { return }
        self.window = window
        await refresh()
    }

    public func refresh() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task {
            await performRefresh()
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func performRefresh() async {
        isRefreshing = true
        defer { isRefreshing = false }

        while true {
            let window = self.window
            do {
                let samples = try await client.instantQuery(HealthQuery.serviceReadings)
                let services = Self.services(from: samples)
                let history = try await fetchHistory(window: window)
                guard window == self.window else { continue }

                self.history = history
                snapshot = HealthSnapshot(
                    services: services,
                    hosts: history.currentHosts,
                    lastRefreshedAt: Date(),
                    serviceReadIssue: services.isEmpty ? Self.serviceReadIssue(from: samples) : nil
                )
                cache?.save(snapshot)
                failure = nil
            } catch {
                guard window == self.window else { continue }
                failure = error
            }
            return
        }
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
    ) async throws(PrometheusFailure) -> HealthHistory {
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
