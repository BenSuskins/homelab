import Foundation
import Observation

@MainActor
@Observable
public final class HomeEventFeed {
    public private(set) var events: [HomeEvent] = []
    /// Nil until a refresh succeeds, which keeps "nothing happened" apart from "not loaded".
    public private(set) var lastRefreshedAt: Date?
    public private(set) var refreshFailed = false
    public private(set) var olderFailed = false

    public var hasOlder: Bool { next != nil }

    private let provider: any HomeEventProviding
    private var next: String?
    private var refreshTask: Task<Void, Never>?
    private var olderTask: Task<Void, Never>?

    public init(provider: any HomeEventProviding) {
        self.provider = provider
    }

    /// Joins a refresh that is already running. The work is not tied to the
    /// caller, so a view that goes away does not turn it into a failure.
    public func refresh() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task {
            await loadNewest()
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    public func loadOlder() async {
        if let olderTask {
            await olderTask.value
            return
        }
        let task = Task {
            await loadNextPage()
            olderTask = nil
        }
        olderTask = task
        await task.value
    }

    private func loadNewest() async {
        guard let page = try? await provider.events(before: nil) else {
            refreshFailed = true
            return
        }
        refreshFailed = false
        olderFailed = false
        lastRefreshedAt = Date()
        // Where the new page meets the rows already loaded, keep the older ones
        // so that a refresh does not lose someone's place.
        guard page.next != nil, let last = page.events.last,
              let overlap = events.firstIndex(where: { $0.id == last.id && $0.time == last.time }) else {
            events = page.events
            next = page.next
            return
        }
        let older = events[(overlap + 1)...]
        if older.isEmpty { next = page.next }
        events = page.events + newRows(in: older, after: page.events)
    }

    private func loadNextPage() async {
        guard let cursor = next else { return }
        let page = try? await provider.events(before: cursor)
        // A refresh may have started the list again while this page was loading.
        guard cursor == next else { return }
        guard let page else {
            olderFailed = true
            return
        }
        olderFailed = false
        events += newRows(in: page.events[...], after: events)
        next = page.next
    }

    /// An event that changed is at the top already, and must not appear twice.
    private func newRows(in rows: ArraySlice<HomeEvent>, after existing: [HomeEvent]) -> [HomeEvent] {
        let known = Set(existing.map(\.id))
        return rows.filter { !known.contains($0.id) }
    }
}
