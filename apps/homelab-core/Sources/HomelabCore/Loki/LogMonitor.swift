import Foundation
import Observation

public struct LogFilters: Equatable, Sendable {
    let host, container: String?
}

public protocol LogsProviding: Sendable {
    func logs(_ filters: LogFilters, seconds: Int) async throws -> LogSnapshot
    func live(_ filters: LogFilters) -> AsyncThrowingStream<LokiLogEntry, Error>
}

public struct LogSnapshot: Sendable, Equatable {
    public let entries: [LokiLogEntry]
    public let hosts: [String]
    public let containers: [String]
    public let lastRefreshedAt: Date?

    public init(
        entries: [LokiLogEntry] = [],
        hosts: [String] = [],
        containers: [String] = [],
        lastRefreshedAt: Date? = nil
    ) {
        self.entries = entries
        self.hosts = hosts
        self.containers = containers
        self.lastRefreshedAt = lastRefreshedAt
    }
}

@MainActor
@Observable
public final class LogMonitor {
    /// How many lines a single read asks Loki for. Also the ceiling the live
    /// tail trims the buffer back to.
    public static let lineLimit = 500

    public private(set) var snapshot = LogSnapshot()
    public private(set) var isRefreshing = false
    public private(set) var isTailing = false
    public private(set) var failure: LogFailure?

    public var selectedHost: String?
    public var selectedContainer: String?
    public var range: TimeInterval = 86_400

    /// Applied here rather than in the query, because there is no level label
    /// to select on — Alloy ships container stdout verbatim. So the window is
    /// fetched whole and narrowed on the device.
    public var selectedLevel: LogLevel?
    public var search: String = ""

    private var refreshTask: Task<Void, Never>?
    private let provider: (any LogsProviding)?
    private var tailTask: Task<Void, Never>?

    public init(provider: (any LogsProviding)? = nil) {
        self.provider = provider
    }

    public var isOffTailnet: Bool {
        if case .unreachable = failure { return true }
        return false
    }

    public var query: LogFilters {
        LogFilters(host: selectedHost, container: selectedContainer)
    }

    /// Newest first: a log you opened on a phone is a log you are reading
    /// because something just happened.
    public var visibleEntries: [LokiLogEntry] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return snapshot.entries.reversed().filter { entry in
            if let selectedLevel, entry.record.level != selectedLevel { return false }
            guard !term.isEmpty else { return true }
            return entry.line.lowercased().contains(term)
                || entry.container?.lowercased().contains(term) == true
        }
    }

    /// How many lines of each level the window holds, before the level filter
    /// is applied — so the chips keep showing the counts you are choosing
    /// between rather than collapsing to one number and a zero.
    public var levelCounts: [LogLevel: Int] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return snapshot.entries.reduce(into: [:]) { counts, entry in
            guard term.isEmpty || entry.line.lowercased().contains(term) else { return }
            counts[entry.record.level, default: 0] += 1
        }
    }

    public var hasFilters: Bool {
        selectedHost != nil || selectedContainer != nil || selectedLevel != nil
            || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func clearFilters() {
        selectedHost = nil
        selectedContainer = nil
        selectedLevel = nil
        search = ""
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
            let query = self.query
            let range = self.range
            guard let provider else { return }
            do {
                let updated = try await provider.logs(query, seconds: Int(range))
                guard query == self.query, range == self.range else { continue }
                snapshot = updated
                failure = nil
            } catch let error as LogFailure {
                guard query == self.query, range == self.range else { continue }
                failure = error
            } catch {
                guard query == self.query, range == self.range else { continue }
                failure = .malformedResponse(String(describing: error))
            }
            return
        }
    }

    public func setTailing(_ enabled: Bool) {
        if enabled {
            startTail()
        } else {
            stopTail()
        }
    }

    public func stopTail() {
        tailTask?.cancel()
        tailTask = nil
        isTailing = false
    }

    private func startTail() {
        stopTail()
        guard let provider else { return }
        isTailing = true
        let query = self.query
        tailTask = Task { [weak self] in
            do {
                for try await entry in provider.live(query) {
                    guard !Task.isCancelled else { return }
                    self?.append(entry)
                }
            } catch let error as LogFailure {
                self?.recordTailFailure(error)
            } catch {
                self?.recordTailFailure(.unreachable(String(describing: error)))
            }
            self?.tailStopped()
        }
    }

    private func append(_ entry: LokiLogEntry) {
        // Loki can re-deliver around a reconnect, and two rows with one `id`
        // makes SwiftUI's `ForEach` misbehave rather than merely look wrong.
        guard !snapshot.entries.contains(where: { $0.id == entry.id }) else { return }

        snapshot = LogSnapshot(
            entries: (snapshot.entries + [entry]).suffix(Self.lineLimit),
            hosts: snapshot.hosts,
            containers: snapshot.containers,
            lastRefreshedAt: snapshot.lastRefreshedAt
        )
    }

    private func recordTailFailure(_ error: LogFailure) {
        failure = error
    }

    private func tailStopped() {
        if !Task.isCancelled { isTailing = false }
    }
}
