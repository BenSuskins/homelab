import Foundation

public enum ReadingFreshness: Equatable, Sendable {
    case unknown, stale, current

    public static let lifetime: TimeInterval = 600

    public init(updated: Date?, failed: Bool, now: Date) {
        guard let updated else { self = .unknown; return }
        // Allow two idle GitHub polling intervals. A failed refresh wins immediately.
        self = failed || now.timeIntervalSince(updated) >= Self.lifetime ? .stale : .current
    }
}

extension StatusSnapshot {
    public func freshness(at now: Date) -> ReadingFreshness {
        ReadingFreshness(updated: lastRefreshedAt, failed: errorMessage != nil, now: now)
    }
}

extension HealthSnapshot {
    public var reportingCount: Int { hosts.filter(\.isReporting).count }

    public var hostDetail: String {
        if hosts.isEmpty { return "Unavailable" }
        if !strainedHosts.isEmpty { return "\(strainedHosts.count) need attention" }
        let missing = hosts.count - reportingCount
        return missing == 0 ? "Healthy" : "\(missing) not reporting"
    }
}

/// The first actionable issue drives both the headline and its destination.
public enum LabOverview: Equatable, Sendable {
    case service(ServiceHealth, Int)
    case host(HostHealth, Int)
    case workflow(RunRow)
    case unknown, stale, missingHosts, missingServices, missingWorkflows, healthy

    public init(health: HealthSnapshot, workflows: StatusSnapshot, healthFailed: Bool, now: Date) {
        let freshness = ReadingFreshness(updated: health.lastRefreshedAt, failed: healthFailed, now: now)
        let runsCurrent = workflows.freshness(at: now) == .current
        if freshness == .current {
            let down = health.downServices
            if let first = down.first { self = .service(first, down.count); return }
            let strained = health.strainedHosts
            if let first = strained.first { self = .host(first, strained.count); return }
        }
        if runsCurrent, let failed = workflows.runRows.first(where: { $0.status == .failed }) {
            self = .workflow(failed)
        } else if freshness == .stale { self = .stale }
        else if freshness == .unknown || health.isEmpty { self = .unknown }
        else if health.hosts.isEmpty || health.reportingCount < health.hosts.count { self = .missingHosts }
        else if health.services.isEmpty { self = .missingServices }
        else if !runsCurrent { self = .missingWorkflows }
        else { self = .healthy }
    }

    public var title: String {
        switch self {
        case .service(_, let count): count == 1 ? "1 service needs attention" : "\(count) services need attention"
        case .host(_, let count): count == 1 ? "1 host needs attention" : "\(count) hosts need attention"
        case .workflow: "A workflow needs attention"
        case .unknown: "Health status unavailable"
        case .stale: "Health data out of date"
        case .missingHosts: "Host readings incomplete"
        case .missingServices: "Services unavailable"
        case .missingWorkflows: "Workflow status unavailable"
        case .healthy: "All systems healthy"
        }
    }
}

extension LabOverview {
    public var headline: String {
        switch self {
        case .service(let service, _): "\(service.name) is down"
        case .host(let host, _): "\(host.host) needs attention"
        case .workflow(let row): "\(row.workflow.displayName) failed"
        default: title
        }
    }
}

extension HostHealth {
    public var pressureDetail: String {
        MetricKind.allCases.compactMap { kind -> String? in
            guard let value = reading(kind), value.isFinite,
                  kind.severity(for: value) != .nominal else { return nil }
            return "\(kind.title) \(kind.format(value))"
        }.joined(separator: " · ")
    }
}

extension StatusSnapshot {
    /// Prefer work awaiting a decision, then live work, then the most recent result.
    public var featuredWorkflow: RunRow? {
        func activity(_ row: RunRow) -> Date {
            row.run?.finishedAt ?? row.run?.startedAt ?? .distantPast
        }
        let recent = runRows.filter { $0.status != .never }.sorted { activity($0) > activity($1) }
        return recent.first { $0.status == .awaitingApproval }
            ?? recent.first { $0.status.isActive } ?? recent.first
    }
}
