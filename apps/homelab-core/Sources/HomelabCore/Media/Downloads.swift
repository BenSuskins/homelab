import Foundation

public struct DownloadsPage: Decodable, Sendable {
    public static let path = "media/downloads"

    public struct Speeds: Decodable, Sendable {
        public let title, detail: String
        public let mode: ScreenToggle
        public let limits: [ScreenNumberField]
    }

    public struct Item: Decodable, Identifiable, Sendable {
        public let id, title, detail, tone: String
        /// Lines to show once the item is tapped.
        public let more: [String]
        public let progress: Double
        public let actions: [ScreenAction]
    }

    public struct Section: Decodable, Sendable {
        public let heading: String
        public let count: String?
        public let items: [Item]
    }

    /// Finished downloads that couldn't be added to the library.
    public struct Stuck: Decodable, Sendable {
        public let notice: String?
        public let rows: [CopyRow]
    }

    /// These change the whole queue.
    public let actions: [ScreenAction]
    public let stuck: Stuck?
    public let active: Section
    /// Opens as a page of its own.
    public let finished: Section?
    public let speeds: Speeds?
    public let notice: String?
    public let empty: ScreenEmpty
}
