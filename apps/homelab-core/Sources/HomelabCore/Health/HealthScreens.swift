import Foundation
import Observation

/// Loads the Health screens for the range that the person chose.
@MainActor
@Observable
public final class HealthScreens {
    /// The last page that loaded. It stays through a failed refresh.
    public private(set) var page: HealthPage?
    public private(set) var isRefreshing = false
    public private(set) var failure: Error?
    /// The chosen range. Until there is one, the server picks.
    private var range: String?

    private var refreshTask: Task<Void, Never>?
    private let client: ScreenClient?
    private let cache: ScreenCache?

    public init(client: ScreenClient? = nil, cache: ScreenCache? = nil) {
        self.client = client
        self.cache = cache
        if let saved = cache?.load() { page = try? JSONDecoder().decode(HealthPage.self, from: saved) }
    }

    /// Shows a tapped range as selected before its page arrives.
    public var selectedRange: String? { range ?? page?.range.selected }

    public func select(_ option: ScreenFilter.Option) async {
        guard option.value != selectedRange else { return }
        range = option.value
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

    /// The page of one host, or nil without a server.
    public func host(_ name: String) async throws -> HostPage? {
        try await client?.load(ranged(HostPage.path(for: name)))
    }

    private func performRefresh() async {
        guard let client else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        while !Task.isCancelled {
            let requested = range
            do {
                let data = try await client.data(ranged(HealthPage.path))
                let latest = try JSONDecoder().decode(HealthPage.self, from: data)
                // Another range was chosen meanwhile.
                guard range == requested else { continue }
                page = latest
                failure = nil
                cache?.save(data)
            } catch {
                guard range == requested else { continue }
                failure = error
            }
            return
        }
    }

    private func ranged(_ path: String) -> String {
        guard let selectedRange else { return path }
        return path + "?window=" + selectedRange
    }
}
