import Foundation
import Observation

@MainActor
@Observable
public final class ActivityMonitor {
    public private(set) var entries: [ActivityEntry] = []
    /// Nil until a read succeeds, which keeps "nothing happened" apart from "not loaded".
    public private(set) var lastRefreshedAt: Date?
    /// What the last read could not load. Earlier entries stay on screen beside it.
    public private(set) var failureMessage: String?

    private let provider: any ActivityProviding
    private var refreshTask: Task<Void, Never>?
    private var revision = 0

    public init(provider: any ActivityProviding) {
        self.provider = provider
    }

    /// Joins a read that is already running.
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

    /// Reads again even if a read is running, because its answer predates a change.
    public func reload() async {
        revision += 1
        await refresh()
    }

    /// Drops one source's entries, including any still on their way.
    public func forget(_ source: String) {
        revision += 1
        entries.removeAll { $0.source == source }
    }

    private func performRefresh() async {
        while true {
            let current = revision
            let result: Result<ActivityFeed, any Error>
            do { result = .success(try await provider.activity()) }
            catch { result = .failure(error) }
            guard current == revision else { continue }
            switch result {
            case .success(let feed): apply(feed)
            case .failure: failureMessage = "Could not load recent activity."
            }
            return
        }
    }

    private func apply(_ feed: ActivityFeed) {
        let kept = entries.filter { feed.failed.contains($0.source) }
        entries = (feed.entries + kept).sorted { ($1.time, $0.id) < ($0.time, $1.id) }
        lastRefreshedAt = Date()
        failureMessage = feed.failed.isEmpty ? nil
            : "Could not load \(feed.failed.map(ActivitySourceID.label).joined(separator: " or "))."
    }
}
