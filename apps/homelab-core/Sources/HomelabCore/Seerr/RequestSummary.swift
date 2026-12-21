import Foundation

extension SeerrRequest {
    public struct Transfer: Decodable, Equatable, Sendable {
        public let fraction: Double?
        public let label: String
    }
}
