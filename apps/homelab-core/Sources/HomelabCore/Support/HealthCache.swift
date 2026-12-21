import Foundation

/// The health screen's half of what `SnapshotCache` does for runs: the last
/// reading, on disk in the App Group, so the health widget has something true
/// to draw when it wakes up off the tailnet — which is most of the time, since
/// a widget refresh is scheduled by iOS rather than by anyone holding the phone.
///
/// Only the snapshot is cached, not the history: a week of range-query points
/// is megabytes, and a chart with no data is a legible empty state whereas a
/// stale chart is a lie with axes on it.
public struct HealthCache: Sendable {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Shared between the app and its widgets. Falls back to the process's own
    /// Application Support directory if the group is not configured, so a
    /// missing entitlement degrades to a private cache rather than a crash.
    public init(appGroup identifier: String) {
        if let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            self.fileURL = container
                .appendingPathComponent("HomelabCore", isDirectory: true)
                .appendingPathComponent("health.json")
        } else {
            self.fileURL = SnapshotCache.defaultFileURL()
                .deletingLastPathComponent()
                .appendingPathComponent("health.json")
        }
    }

    // The widget fetches services only. Its timestamp must never refresh or
    // replace the app's host readings.
    public var servicesOnly: HealthCache {
        HealthCache(fileURL: fileURL.deletingLastPathComponent().appendingPathComponent("services.json"))
    }

    public func latestForWidget() -> HealthSnapshot? {
        [load(), servicesOnly.load()].compactMap { $0 }.max {
            ($0.lastRefreshedAt ?? .distantPast) < ($1.lastRefreshedAt ?? .distantPast)
        }
    }

    public func load() -> HealthSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        do { return try JSONCoding.decoder.decode(HealthSnapshot.self, from: data) }
        catch {
            Diagnostics.shared.record(DiagnosticEvent(feature: .cache, operation: .decode, outcome: .decoding))
            return nil
        }
    }

    public func save(_ snapshot: HealthSnapshot) {
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let data = try? JSONCoding.encoder.encode(snapshot) else { return }
        do { try data.write(to: fileURL, options: .atomic) }
        catch { Diagnostics.shared.record(DiagnosticEvent(feature: .cache, operation: .write, outcome: .storage)) }
    }
}

/// One encoder and one decoder for everything this package persists, so two
/// caches cannot drift onto different date strategies and fail to read each
/// other's files.
enum JSONCoding {
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}
