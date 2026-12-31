import Foundation

public struct DownloadsPage: Decodable, Sendable {
    public static let path = "media/downloads"

    public struct Speeds: Decodable, Sendable {
        public let mode: ScreenToggle
        public let limits: [ScreenNumberField]
    }

    public struct Item: Decodable, Identifiable, Sendable {
        public let id, title, detail, tone: String
        public let progress: Double
        public let actions: [ScreenAction]
    }

    public let heading: String
    public let actions: [ScreenAction]
    public let speeds: Speeds?
    public let notice: String?
    public let items: [Item]
    public let empty: ScreenEmpty
}

extension DownloadsPage.Item {
    public func libraryStatus(in requests: [SeerrRequest]) -> String? {
        for request in requests {
            if let reading = request.libraryReadings?[id.lowercased()] { return reading }
        }

        return nil
    }
}
