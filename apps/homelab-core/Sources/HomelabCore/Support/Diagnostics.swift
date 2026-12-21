import Foundation
import Darwin

/// Only closed sets of values can enter the diagnostic store. Never add request
/// data, error descriptions, or other strings supplied by a remote service.
public enum DiagnosticFeature: String, Codable, Sendable {
    case github, authentication, prometheus, loki, plex, seerr, downloads, cache, widget
}
public enum DiagnosticOperation: String, Codable, Sendable {
    case request, stream, discovery, connection, decode, authentication, refresh, read, write, deployment, pullRequest
}
public enum DiagnosticOutcome: String, Codable, Sendable {
    case success, cancelled, timeout, network, tls, http, decoding, unavailable, storage, fallback, other
}
public struct DiagnosticEvent: Codable, Sendable {
    public let timestamp: Date
    public let feature: DiagnosticFeature
    public let operation: DiagnosticOperation
    public let outcome: DiagnosticOutcome
    public let status: Int?
    public let durationMilliseconds: Int?

    public init(feature: DiagnosticFeature, operation: DiagnosticOperation, outcome: DiagnosticOutcome,
                status: Int? = nil, durationMilliseconds: Int? = nil) {
        self.timestamp = Date()
        self.feature = feature
        self.operation = operation
        self.outcome = outcome
        self.status = status.flatMap { (100...599).contains($0) ? $0 : nil }
        self.durationMilliseconds = durationMilliseconds.map { max(0, min($0, 3_600_000)) }
    }
}

/// Cross-process lock protects read/modify/write and clear across the app and
/// widget. Failure to write diagnostics must never interfere with the app.
public final class Diagnostics: @unchecked Sendable {
    public static let shared: Diagnostics = {
        #if os(iOS)
        let group = HomelabConfiguration.iOS.appGroup ?? ""
        return Diagnostics(directory: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Diagnostics", isDirectory: true))
        #else
        return Diagnostics(directory: nil)
        #endif
    }()
    private let directory: URL?
    private let limit: Int
    public init(directory: URL?, limit: Int = 500) {
        self.directory = directory
        self.limit = max(1, limit)
    }

    public func record(_ event: DiagnosticEvent) {
        withLock { file in
            var events = read(file)
            // Repeated polling failures need one useful observation, not hundreds.
            if let last = events.last, event.timestamp.timeIntervalSince(last.timestamp) < 30,
               last.feature == event.feature, last.operation == event.operation,
               last.outcome == event.outcome, last.status == event.status { return }
            events.append(event)
            if events.count > limit { events.removeFirst(events.count - limit) }
            if let data = try? JSONEncoder().encode(events) { try? data.write(to: file, options: .atomic) }
        }
    }
    public func events() -> [DiagnosticEvent] {
        var result: [DiagnosticEvent] = []
        withLock { result = read($0) }
        return result
    }
    public func clear() { withLock { try? FileManager.default.removeItem(at: $0) } }

    private func read(_ file: URL) -> [DiagnosticEvent] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([DiagnosticEvent].self, from: data)) ?? []
    }
    private func withLock(_ body: (URL) -> Void) {
        guard let directory else { return }
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { return }
        let descriptor = open(directory.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { return }
        defer { flock(descriptor, LOCK_UN) }
        body(directory.appendingPathComponent("events.json"))
    }

    public static func outcome(for error: Error) -> DiagnosticOutcome {
        if error is CancellationError { return .cancelled }
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return .other }
        switch error.code {
        case NSURLErrorCancelled: return .cancelled
        case NSURLErrorTimedOut: return .timeout
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
             NSURLErrorClientCertificateRequired: return .tls
        default: return .network
        }
    }
    public func failure(_ feature: DiagnosticFeature, _ operation: DiagnosticOperation, error: Error) {
        record(DiagnosticEvent(feature: feature, operation: operation, outcome: Self.outcome(for: error)))
    }
}
