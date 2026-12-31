import Foundation

/// The Deployments screen, as the server describes it.
public struct DeploymentsPage: Decodable, Sendable {
    static let path = "deployments"

    public struct Workflows: Decodable, Sendable {
        public let heading, summary: String
        public let rows: [Workflow]
    }

    public struct Workflow: Decodable, Identifiable, Sendable {
        public let title, detail, status, tone: String
        public let active: Bool
        public let url: URL
        public let action: ScreenAction?

        public var id: String { title }
    }

    public struct Run: Decodable, Identifiable, Sendable {
        public let id, title, detail, tone: String
        public let age: String?
        public let url: URL
    }

    public struct Pulls: Decodable, Sendable {
        public let heading, summary: String
        public let rows: [Pull]
        public let empty: ScreenEmpty?
    }

    public struct Pull: Decodable, Identifiable, Sendable {
        /// Loads the page of this pull request.
        public let path: String
        public let name, title, detail, symbol: String
        public let status: ScreenStatus
        public let action: ScreenAction?

        public var id: String { path }
    }

    let wait: Int
    public let workflows: Workflows
    public let runs: [Run]
    public let pulls: Pulls

    /// How long to leave before the next look.
    var delay: Duration { .seconds(max(wait, 1)) }
}

public struct PullPage: Decodable, Sendable {
    public let title, detail, target, status, body, empty: String
    public let note: String?
    public let action: ScreenAction?
    public let link: ScreenLink
}
