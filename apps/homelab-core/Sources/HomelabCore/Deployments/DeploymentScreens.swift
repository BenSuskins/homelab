import Foundation
import Observation

/// Loads the Deployments screens and posts their actions.
@MainActor
@Observable
public final class DeploymentScreens {
    /// The last page that loaded. It stays through a failed refresh.
    public private(set) var page: DeploymentsPage?
    public private(set) var isRefreshing = false
    public private(set) var failure: Error?
    /// Why the last action did not work.
    public private(set) var refusal: Error?
    /// Goes up after every action, so that `follow` can start again with a new pace.
    public private(set) var revision = 0
    private var busy: Set<String> = []

    private var refreshTask: Task<Void, Never>?
    private let client: ScreenClient?
    private let authorisation: any WriteAuthorising

    public init(client: ScreenClient? = nil, authorisation: any WriteAuthorising = AlwaysAuthorised()) {
        self.client = client
        self.authorisation = authorisation
    }

    public func isBusy(_ action: ScreenAction) -> Bool { action.path.map(busy.contains) ?? false }

    /// Refreshes at the pace that the server asks for, until the task is cancelled.
    public func follow() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: page?.delay ?? .seconds(60)) } catch { return }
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

    /// The page of one pull request, or nil without a server.
    public func pull(_ path: String) async throws -> PullPage? {
        try await client?.load(path)
    }

    /// Returns whether the server did it. A person who turns down Face ID has only changed their mind.
    @discardableResult
    public func perform(_ action: ScreenAction) async -> Bool {
        guard let client, let path = action.path, !busy.contains(path) else { return false }
        busy.insert(path)
        defer { busy.remove(path) }
        if let reason = action.authorize {
            guard await authorisation.authorise(reason: reason) else { return false }
        }
        refusal = nil
        do {
            try await client.post(path)
        } catch {
            refusal = error
            return false
        }
        revision += 1
        await refresh()
        return true
    }

    public func dismissRefusal() { refusal = nil }

    private func performRefresh() async {
        guard let client else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        while !Task.isCancelled {
            let started = revision
            do {
                let latest: DeploymentsPage = try await client.load(DeploymentsPage.path)
                // An action went through meanwhile, so this page is already old.
                guard revision == started else { continue }
                page = latest
                failure = nil
            } catch {
                guard revision == started else { continue }
                failure = error
            }
            return
        }
    }
}
