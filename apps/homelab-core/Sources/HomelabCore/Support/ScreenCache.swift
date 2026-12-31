import Foundation

/// Keeps the last answer for one screen, so that it has something to show away from the server.
public struct ScreenCache: Sendable {
    private let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    public init(name: String) {
        fileURL = URL.cachesDirectory.appendingPathComponent("Screens", isDirectory: true)
            .appendingPathComponent(name + ".json")
    }

    public func load() -> Data? { try? Data(contentsOf: fileURL) }

    public func save(_ data: Data) {
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }

    public func clear() { try? FileManager.default.removeItem(at: fileURL) }
}
