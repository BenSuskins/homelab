import Foundation
import Observation

/// Loads the summary on Home, and notices when the server itself is away.
@MainActor
@Observable
public final class HomeScreens {
    /// The last page that loaded. It stays through a failed refresh.
    public private(set) var page: HomePage?
    public private(set) var isRefreshing = false
    public private(set) var failure: Error?

    private var refreshTask: Task<Void, Never>?
    private let client: ScreenClient?
    private let cache: ScreenCache?

    public init(client: ScreenClient? = nil, cache: ScreenCache? = nil) {
        self.client = client
        self.cache = cache
        if let saved = cache?.load() { page = try? JSONDecoder().decode(HomePage.self, from: saved) }
    }

    /// Nothing answered, or something in front of the server did.
    public var isServerDown: Bool {
        switch failure {
        case let refusal as ScreenFailure: refusal.isOutage
        case let error as URLError: error.code != .resourceUnavailable
        default: false
        }
    }

    public var isSignedOut: Bool { (failure as? ScreenFailure)?.isSignedOut ?? false }

    /// Refreshes at the pace that the server asks for, until the task is cancelled.
    public func follow() async {
        while !Task.isCancelled {
            await refresh()
            let next = failure == nil ? page?.delay : nil
            do { try await Task.sleep(for: next ?? .seconds(60)) } catch { return }
        }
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
        guard let client else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let data = try await client.data(HomePage.path)
            page = try JSONDecoder().decode(HomePage.self, from: data)
            failure = nil
            cache?.save(data)
        } catch {
            failure = error
        }
    }
}
