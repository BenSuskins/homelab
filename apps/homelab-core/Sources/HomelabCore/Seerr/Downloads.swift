import Foundation

public struct Torrent: Decodable, Identifiable, Sendable {
    public let id, name, status: String
    public let stopped: Bool
    public let retryTitle: String?
    public let progress: Double
    let size: Int64
    let speed: Int64?
    let eta, priority: Int?

    public var detail: String {
        var parts = [status, ByteCountFormatter.string(fromByteCount: size, countStyle: .file)]
        if let priority { parts.append("Queue #\(priority)") }
        if let speed { parts.append(ByteCountFormatter.string(fromByteCount: speed, countStyle: .file) + "/s") }
        if let eta { parts.append("ETA " + Duration.seconds(eta).formatted(.time(pattern: .hourMinuteSecond))) }
        return parts.joined(separator: " · ")
    }
}

public struct HomelabDownloads: Sendable {
    public enum Action: String, Sendable { case pause, resume, retry, remove, deleteFiles }
    public enum QueueAction: String, Sendable { case pause, resume }
    public enum Direction: String, Sendable, Encodable { case download, upload }
    public enum Failure: Error { case unauthorized, forbidden, route, rejected, modeChanged }

    public struct Limits: Decodable, Sendable {
        public let turtle: Bool
        public let maximumKiB: Int
        let download, upload: Int

        public func label(_ direction: Direction) -> String {
            let bytes = direction == .download ? download : upload
            if bytes <= 0 { return "Unlimited" }
            if bytes % 1024 != 0 { return "\(bytes) B/s" }
            return "\(bytes / 1024) KiB/s"
        }
    }

    private struct Command: Encodable {
        let action: String
        var id: String?
        var all: Bool?
        var direction: Direction?
        var turtle: Bool?
        var kib: Int?
    }

    private let transport: any ServerTransport

    public init(transport: any ServerTransport = HomelabTransport(service: .qbittorrent)) {
        self.transport = transport
    }

    public func list() async throws -> [Torrent] {
        try await read("queue")
    }

    public func limits() async throws -> Limits {
        try await read("limits")
    }

    public func perform(_ action: Action, on item: Torrent) async throws {
        try await send(Command(action: action.rawValue, id: item.id))
    }

    public func performAll(_ action: QueueAction) async throws {
        try await send(Command(action: action.rawValue, all: true))
    }

    public func setTurtleMode(_ enabled: Bool) async throws {
        try await send(Command(action: "setMode", turtle: enabled))
    }

    public func setLimit(_ direction: Direction, kib: Int, turtle: Bool) async throws {
        try await send(Command(action: "setLimit", direction: direction, turtle: turtle, kib: kib))
    }

    private func read<Value: Decodable>(_ path: String) async throws -> Value {
        let data = try await call(path)
        return try JSONDecoder().decode(Value.self, from: data)
    }

    private func send(_ command: Command) async throws {
        _ = try await call("commands", body: JSONEncoder().encode(command))
    }

    private func call(_ path: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: "/" + path) else { throw Failure.rejected }
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        let response = try await transport.send(request)
        switch response.statusCode {
        case 200, 204: return response.data
        case 401: throw Failure.unauthorized
        case 403: throw Failure.forbidden
        case 409: throw Failure.modeChanged
        case 502: throw Failure.route
        default: throw Failure.rejected
        }
    }
}

extension Torrent {
    public func libraryStatus(in requests: [SeerrRequest]) -> String? {
        for request in requests {
            if let reading = request.libraryReadings?[id.lowercased()] { return reading }
        }

        return nil
    }
}
