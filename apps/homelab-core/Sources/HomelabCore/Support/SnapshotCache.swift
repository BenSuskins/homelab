import Foundation

/// Persists the last snapshot so a surface has something to draw the instant it
/// opens, rather than an empty box for the length of a round trip.
public struct SnapshotCache: Sendable {
    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSTemporaryDirectory())

        return base
            .appendingPathComponent("HomelabMenuBar", isDirectory: true)
            .appendingPathComponent("snapshot.json")
    }

    public func load() -> StatusSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONCoding.decoder.decode(StatusSnapshot.self, from: data)
    }

    public func save(_ snapshot: StatusSnapshot) {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        guard let data = try? JSONCoding.encoder.encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
