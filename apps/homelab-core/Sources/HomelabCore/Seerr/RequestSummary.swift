import Foundation

extension SeerrRequest {
    public var availabilityStatus: Int? { media?.status(is4k: is4k == true) }

    private enum Progress: String, CaseIterable {
        case pending, downloading, processing, ready, issue, unknown
    }

    // Each personal request contributes to exactly one count, for its own quality.
    private var progress: Progress {
        Progress(rawValue: category ?? "") ?? .unknown
    }

    var needsAttention: Bool { progress == .issue }

    public static func summary(_ requests: [SeerrRequest]) -> String {
        let counts = requests.reduce(into: [Progress: Int]()) { $0[$1.progress, default: 0] += 1 }
        return Progress.allCases.compactMap { progress -> String? in
            guard let count = counts[progress] else { return nil }
            if progress == .issue { return count == 1 ? "1 needs attention" : "\(count) need attention" }
            return "\(count) \(progress.rawValue)"
        }.joined(separator: " · ")
    }
}

extension SeerrRequest {
    public struct QueueItem: Decodable, Equatable, Sendable {
        struct Episode: Decodable, Equatable, Sendable {
            let seasonNumber: Int?
        }

        let episode: Episode?
        let downloadId: String?
        let status: String?
        let size: Double?
        let sizeLeft: Double?
        let timeLeft: String?
    }

    public struct Transfer: Decodable, Equatable, Sendable {
        public enum Stage: String, Decodable, Sendable {
            case failed = "Download failed"
            case downloading = "Downloading"
            case paused = "Paused"
            case queued = "Queued"
            case completed = "Downloaded"
            case processing = "Processing"
        }

        public let stage: Stage
        public let fraction: Double?
        public let remaining: String?

        public var label: String {
            var parts = [stage.rawValue]
            if let fraction { parts.append("\(Int((fraction * 100).rounded(.down)))%") }
            if let remaining { parts.append("\(remaining) left") }
            return parts.joined(separator: " · ")
        }
    }

}

extension SeerrRequest {
    /// A refreshed copy supersedes its original without dropping other seasons or qualities.
    public static func forTitle(refreshed: Self?, original: Self?, related: [Self]) -> [Self] {
        var seen = Set<Int>()
        return ([refreshed, original].compactMap { $0 } + related).filter { seen.insert($0.id).inserted }
    }
}
