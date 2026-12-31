import Foundation

public struct DownloadsPage: Decodable, Sendable {
    public static let path = "media/downloads"

    public struct Speeds: Decodable, Sendable {
        public let mode: ScreenToggle
        public let limits: [ScreenNumberField]
    }

    public struct Item: Decodable, Identifiable, Sendable {
        public let id, title, detail, tone: String
        /// How the download is getting on in the library.
        public let note: String?
        public let progress: Double
        public let actions: [ScreenAction]
    }

    /// Finished downloads that couldn't be added to the library.
    public struct Stuck: Decodable, Sendable {
        public let heading: String
        public let notice: String?
        public let rows: [CopyRow]
    }

    public let heading: String
    public let actions: [ScreenAction]
    public let speeds: Speeds?
    public let notice: String?
    public let stuck: Stuck?
    public let items: [Item]
    public let empty: ScreenEmpty
}
