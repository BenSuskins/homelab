import Foundation
import Observation

/// Loads the Logs screen for what the person chose, and follows new lines.
@MainActor
@Observable
public final class LogScreens {
    /// The last page that loaded. It stays through a failed refresh.
    public private(set) var page: LogPage?
    public private(set) var isRefreshing = false
    public private(set) var isLive = false
    public private(set) var failure: Error?
    /// What the person chose, by query name. The server decides the rest.
    private var choices: [String: String] = [:]

    private var refreshTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private let client: ScreenClient?

    public init(client: ScreenClient? = nil) { self.client = client }

    public var search: String { choices[LogPage.Parameter.search] ?? "" }

    /// Shows a tapped option as selected before its page arrives.
    public func selection(of filter: ScreenFilter) -> ScreenFilter.Option? {
        let value = choices[filter.name] ?? filter.selected
        return filter.options.first { $0.value == value }
    }

    public func isSelected(_ level: LogPage.Level) -> Bool {
        choices[LogPage.Parameter.level].map { $0 == level.value } ?? level.selected
    }

    /// Shows the logs of one host, or of all of them, and follows them.
    public func open(host: String?) async {
        choices[LogPage.Parameter.host] = host
        await resume()
    }

    public func choose(_ value: String, for name: String) async {
        choices[name] = value
        await refresh()
    }

    /// Tapping the selected level goes back to all of them.
    public func toggle(_ level: LogPage.Level) async {
        await choose(isSelected(level) ? "" : level.value, for: LogPage.Parameter.level)
    }

    public func find(_ text: String) async {
        guard text != search else { return }
        await choose(text, for: LogPage.Parameter.search)
    }

    /// Drops every filter and keeps the range.
    public func clearFilters() async {
        choices = choices.filter { $0.key == page?.range.name }
        await refresh()
    }

    public func pause() {
        liveTask?.cancel()
        liveTask = nil
        isLive = false
    }

    public func resume() async {
        isLive = true
        await refresh()
    }

    public func refresh() async {
        // The live updates belong to the previous choices.
        liveTask?.cancel()
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task {
            await performRefresh()
            refreshTask = nil
            if isLive { follow() }
        }
        refreshTask = task
        await task.value
    }

    private func performRefresh() async {
        guard let client else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        while !Task.isCancelled {
            let requested = query
            do {
                let latest: LogPage = try await client.load("logs" + requested)
                // Something else was chosen meanwhile.
                guard query == requested else { continue }
                page = latest
                failure = nil
            } catch {
                guard query == requested else { continue }
                failure = error
                isLive = false
            }
            return
        }
    }

    private func follow() {
        liveTask?.cancel()
        guard let client else { return }
        let updates: AsyncThrowingStream<LogPage.List, Error> = client.updates("logs/live" + query)
        liveTask = Task { [weak self] in
            var ending: Error?
            do {
                for try await update in updates {
                    guard !Task.isCancelled else { return }
                    self?.apply(update)
                }
            } catch { ending = error }
            guard !Task.isCancelled else { return }
            self?.isLive = false
            if let ending { self?.failure = ending }
        }
    }

    /// The first update holds the whole list, so its count leaves no older rows.
    private func apply(_ update: LogPage.List) {
        guard let current = page?.list else { return }
        page?.list = update.following(current)
        failure = nil
    }

    private var query: String {
        let chosen = choices.sorted { $0.key < $1.key }.map { $0.key + "=" + QueryEncoding.escape($0.value) }
        return chosen.isEmpty ? "" : "?" + chosen.joined(separator: "&")
    }
}
