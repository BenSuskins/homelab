import Foundation

extension SeerrRequest {
    public var availabilityStatus: Int? { media?.status(is4k: is4k == true) }

    private enum Progress: String, CaseIterable {
        case pending, downloading, processing, ready, issue, unknown
    }

    // Each personal request contributes to exactly one count, for its own quality.
    private var progress: Progress {
        let availability = availabilityStatus.flatMap(SeerrMediaAvailability.init(rawValue:))
        if status == 3 || status == 4 || availability == .blocklisted || availability == .deleted {
            return .issue
        }
        if status == 1 { return .pending }
        if status == 5 || availability == .available { return .ready }
        if let transfer {
            if transfer.stage == .failed { return .issue }
            if transfer.stage == .downloading { return .downloading }
        }
        if status == 2 || availability != nil { return .processing }
        return .unknown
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

    public struct Transfer: Equatable, Sendable {
        public enum Stage: String, Sendable {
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

    /// Seerr returns the whole title queue. Limit it to the requested copy and
    /// seasons. A season pack can have one entry per episode with the same ID.
    public var transfer: Transfer? {
        let availability = availabilityStatus.flatMap(SeerrMediaAvailability.init(rawValue:))
        guard status == 2, availability != .available, availability != .deleted, availability != .blocklisted,
              let queue = is4k == true ? media?.downloadStatus4k : media?.downloadStatus else { return nil }
        let selected = Set((seasons ?? []).map(\.seasonNumber))
        var seen = Set<String>()
        let items = queue.filter { item in
            if !selected.isEmpty {
                guard let season = item.episode?.seasonNumber, selected.contains(season) else { return false }
            }
            guard let id = item.downloadId, !id.isEmpty else { return true }
            return seen.insert(id).inserted
        }
        guard !items.isEmpty else { return nil }
        let states = Set(items.map { $0.status?.lowercased() ?? "" })
        let stage: Transfer.Stage
        if states.contains("failed") { stage = .failed }
        else if states.contains("downloading") { stage = .downloading }
        else if states == ["paused"] { stage = .paused }
        else if states == ["queued"] { stage = .queued }
        else if states == ["completed"] { stage = .completed }
        else { stage = .processing }

        var size = 0.0
        var left = 0.0
        for item in items {
            guard let bytes = item.size, let pending = item.sizeLeft,
                  bytes.isFinite, bytes > 0, (0...bytes).contains(pending) else {
                return Transfer(stage: stage, fraction: nil, remaining: nil)
            }
            size += bytes
            left += pending
        }
        guard size.isFinite else { return Transfer(stage: stage, fraction: nil, remaining: nil) }
        // A single transfer's ETA is misleading for a batch.
        let eta = items.count == 1 && left > 0 && stage == .downloading ? items.first?.timeLeft : nil
        let validETA = eta.flatMap { value in
            value.range(of: #"^(?:[0-9]+\.)?[0-9]+:[0-5][0-9]:[0-5][0-9]$"#, options: .regularExpression) == nil ? nil : value
        }
        return Transfer(stage: stage, fraction: (size - left) / size, remaining: validETA)
    }
}

extension SeerrRequest {
    /// A refreshed copy supersedes its original without dropping other seasons or qualities.
    public static func forTitle(refreshed: Self?, original: Self?, related: [Self]) -> [Self] {
        var seen = Set<Int>()
        return ([refreshed, original].compactMap { $0 } + related).filter { seen.insert($0.id).inserted }
    }
}
