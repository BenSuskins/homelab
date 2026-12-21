import Foundation
import Observation

public enum HealthFailure: Error, Equatable, Sendable {
    /// The tailnet is not up, or Prometheus is down. Distinct from every other
    /// case because it is the expected state off the tailnet, not a fault.
    case unreachable(String)
    case queryRejected(String)
    case malformedResponse(String)

    public var displayMessage: String {
        switch self {
        case .unreachable:
            "Not connected to the tailnet"
        case .queryRejected(let detail):
            detail.isEmpty ? "Health request failed" : detail
        case .malformedResponse:
            "Unexpected health response"
        }
    }
}

public struct HealthDashboard: Decodable, Sendable {
    public let snapshot: HealthSnapshot
    public let history: HealthHistory

    public init(snapshot: HealthSnapshot, history: HealthHistory) {
        self.snapshot = snapshot
        self.history = history
    }
}

public protocol HealthProviding: Sendable {
    func dashboard(_ window: MetricWindow) async throws -> HealthDashboard
}

@MainActor
@Observable
public final class HealthMonitor {
    public private(set) var snapshot: HealthSnapshot = HealthSnapshot()
    public private(set) var history: HealthHistory = HealthHistory()
    public private(set) var isRefreshing = false
    /// A failed refresh leaves the last successful snapshot available for reference.
    public private(set) var failure: HealthFailure?

    /// How far back the charts look. Setting it does not fetch — the view calls
    /// `refresh()`. A change during a refresh loads the latest window before
    /// the refresh completes.
    public var window: MetricWindow = .sixHours

    private var refreshTask: Task<Void, Never>?
    private let provider: (any HealthProviding)?
    private let cache: HealthCache?

    public init(provider: (any HealthProviding)? = nil, cache: HealthCache? = nil) {
        self.provider = provider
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

        guard let provider else { return }
        while !Task.isCancelled {
            let window = self.window
            do {
                let dashboard = try await provider.dashboard(window)
                guard self.window == window else { continue }
                guard !Task.isCancelled else { return }
                history = dashboard.history
                snapshot = dashboard.snapshot
                cache?.save(snapshot)
                failure = nil
            } catch {
                guard self.window == window else { continue }
                failure = error as? HealthFailure ?? .unreachable(error.localizedDescription)
            }
            return
        }
    }
}
