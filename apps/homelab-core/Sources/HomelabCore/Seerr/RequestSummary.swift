import Foundation

extension SeerrRequest {
    public var availabilityStatus: Int? { media?.status(is4k: is4k == true) }

    private enum Progress: String, CaseIterable {
        case pending, processing, ready, issue, unknown
    }

    // Each personal request contributes to exactly one count, for its own quality.
    private var progress: Progress {
        let availability = availabilityStatus.flatMap(SeerrMediaAvailability.init(rawValue:))
        if status == 3 || status == 4 || availability == .blocklisted || availability == .deleted {
            return .issue
        }
        if status == 1 { return .pending }
        if status == 5 || availability == .available { return .ready }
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
