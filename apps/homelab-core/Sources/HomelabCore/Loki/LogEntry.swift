import Foundation

public enum LogFailure: Error, Equatable, Sendable {
    case unreachable(String)
    case queryRejected(String)
    case malformedResponse(String)

    public var displayMessage: String {
        switch self {
        case .unreachable:
            "Not connected to the tailnet"
        case .queryRejected(let detail):
            detail.isEmpty ? "Loki rejected the query" : detail
        case .malformedResponse:
            "Unexpected response from Loki"
        }
    }
}

public struct LokiLogEntry: Decodable, Sendable, Equatable, Identifiable {
    enum CodingKeys: CodingKey { case timestamp, labels, line }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(timestamp: values.decode(Date.self, forKey: .timestamp),
                      labels: values.decode([String: String].self, forKey: .labels),
                      line: values.decode(String.self, forKey: .line))
    }

    public let timestamp: Date
    public let labels: [String: String]
    public let line: String

    /// The line taken apart. Parsed once here rather than on every access,
    /// because a list of five hundred rows reads it while you scroll.
    public let record: LogRecord

    public var id: String {
        let labelText = labels.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ",")
        return "\(timestamp.timeIntervalSince1970)-\(labelText)-\(line)"
    }

    public var host: String? { labels["host"] }
    public var container: String? { labels["container"] }

    /// Read out of the line itself, because Alloy's `loki.source.docker` ships
    /// container stdout verbatim: there is no level label to read, and every
    /// container writes its own format. `LogRecord` reads a declared level
    /// where the line has one and guesses otherwise, and a guess only ever
    /// tints a row — `record.declaresLevel` is what the filter trusts.
    public var level: LogLevel { record.level }

    /// The stamp the container wrote, when it wrote one, falling back to the
    /// one Loki ingested the line with. They differ by the ingest delay, and on
    /// a bad afternoon that delay is the thing you are looking at.
    public var writtenAt: Date { record.timestamp ?? timestamp }

    public init(timestamp: Date, labels: [String: String], line: String) {
        self.timestamp = timestamp
        self.labels = labels
        self.line = line
        self.record = LogRecord(line: line)
    }
}

/// How loud a log line is. Deliberately coarse — three levels and a default —
/// because the point is to make the red ones findable while scrolling, not to
/// reproduce whatever taxonomy the container happens to use.
public enum LogLevel: String, Sendable, Equatable, CaseIterable, Codable {
    case error
    case warning
    case info
    case debug

    public init(line: String) {
        // Only the start of the line: a line that merely mentions "error" in a
        // URL or a payload is not an error line.
        let head = line.prefix(90).lowercased()

        if head.contains("error") || head.contains("fatal") || head.contains("panic")
            || head.contains(" err ") || head.contains("level=error") {
            self = .error
        } else if head.contains("warn") || head.contains("level=warn") {
            self = .warning
        } else if head.contains("debug") || head.contains("level=debug") || head.contains("trace") {
            self = .debug
        } else {
            self = .info
        }
    }

    /// A level the line actually declared — `level=warn`, `"severity":"ERROR"`,
    /// a leading `[info]`. Nil rather than a default, so a caller can tell a
    /// declared level from a guessed one.
    public init?(token: String) {
        switch token.trimmingCharacters(in: CharacterSet(charactersIn: "\"[] \t")).lowercased() {
        case "error", "err", "eror", "fatal", "critical", "crit", "panic",
             "alert", "emerg", "emergency", "severe":
            self = .error
        case "warn", "warning", "wrn":
            self = .warning
        case "info", "information", "inf", "notice", "log":
            self = .info
        case "debug", "dbg", "trace", "verbose", "fine":
            self = .debug
        default:
            return nil
        }
    }

    public var label: String {
        switch self {
        case .error: "ERR"
        case .warning: "WARN"
        case .info: "INFO"
        case .debug: "DBG"
        }
    }

    /// Loudest first, which is the order the filter chips are shown in.
    public static let bySeverity: [LogLevel] = [.error, .warning, .info, .debug]

    /// Whether the line is worth colouring at all. Info and debug are the
    /// overwhelming majority and stay in the body colour.
    public var isNotable: Bool {
        self == .error || self == .warning
    }
}
