import Foundation

public struct ServerResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let data: Data

    public init(statusCode: Int, headers: [String: String], data: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.data = data
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

public protocol ServerTransport: Sendable {
    func send(_ request: URLRequest) async throws -> ServerResponse

    /// Every message that the server sends on this path, until one side hangs up.
    func updates(_ request: URLRequest) -> AsyncThrowingStream<Data, Error>
}

extension ServerTransport {
    public func updates(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

/// Relative API operations are always resolved against the signed-in Homelab origin.
public struct HomelabTransport: ServerTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> ServerResponse {
        guard let backend = await Backend.current() else { throw URLError(.resourceUnavailable) }
        let routed = try backend.routed(request)
        let (data, response) = try await Backend.network.data(for: routed)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        headers["X-Homelab-Media"] = http.value(forHTTPHeaderField: "X-Homelab-Media")
        return ServerResponse(statusCode: http.statusCode, headers: headers, data: data)
    }

    public func updates(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    guard let backend = await Backend.current() else { throw URLError(.resourceUnavailable) }
                    var routed = try backend.routed(request)
                    routed.url = routed.url.flatMap { url in
                        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
                        parts?.scheme = "wss"
                        return parts?.url
                    }
                    let task = Backend.network.webSocketTask(with: routed)
                    // The first message holds a whole list, which can pass the usual 1 MB.
                    task.maximumMessageSize = 32 << 20
                    task.resume()
                    defer { task.cancel(with: .normalClosure, reason: nil) }
                    while !Task.isCancelled {
                        switch try await task.receive() {
                        case .data(let bytes): continuation.yield(bytes)
                        case .string(let text): continuation.yield(Data(text.utf8))
                        @unknown default: continue
                        }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }
}
