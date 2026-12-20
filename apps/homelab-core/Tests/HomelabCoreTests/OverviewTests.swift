import Foundation
import Testing
@testable import HomelabCore

struct OverviewTests {
    let now = Date(timeIntervalSince1970: 100000)
    var health: HealthSnapshot {
        HealthSnapshot(services: [.init(name: "Plex", host: "Media", isUp: true)],
                       hosts: [.init(host: "Media", load1: 0.1)], lastRefreshedAt: now)
    }
    var workflows: StatusSnapshot {
        .make(runs: [:], pullRequests: [], lastRefreshedAt: now)
    }

    @Test func priority() {
        var runs = workflows
        var lab = health
        func status() -> LabOverview {
            LabOverview(health: lab, workflows: runs, healthFailed: false, now: now)
        }
        #expect(status() == .healthy)
        let row = RunRow(workflow: .update, status: .failed, run: nil)
        runs.runRows[0] = row
        #expect(status() == .workflow(row))
        let host = HostHealth(host: "Media", cpuUsedFraction: 0.99)
        lab.hosts = [host]
        #expect(status() == .host(host, 1))
        let down = ServiceHealth(name: "Plex", host: "Media", isUp: false)
        lab.services = [down]
        #expect(status() == .service(down, 1))
        #expect(LabOverview(health: lab, workflows: runs, healthFailed: true, now: now) == .workflow(row))
    }

    @Test func missingReadings() {
        var lab = health
        lab.hosts = []
        #expect(lab.hostDetail == "Unavailable")
        #expect(LabOverview(health: lab, workflows: workflows, healthFailed: false, now: now) == .missingHosts)
        lab.hosts = health.hosts + [.init(host: "Docker")]
        #expect(lab.hostDetail == "1 not reporting")
        #expect(LabOverview(health: lab, workflows: workflows, healthFailed: false, now: now) == .missingHosts)
        lab = health
        lab.services = []
        #expect(LabOverview(health: lab, workflows: workflows, healthFailed: false, now: now) == .missingServices)
    }

    @Test func freshness() {
        #expect(StatusSnapshot.placeholder.freshness(at: now) == .unknown)
        #expect(workflows.freshness(at: now.addingTimeInterval(600)) == .stale)
        var runs = workflows
        runs.errorMessage = "Offline"
        #expect(runs.freshness(at: now) == .stale)
        #expect(LabOverview(health: health, workflows: runs, healthFailed: false, now: now) == .missingWorkflows)
        #expect(LabOverview(health: health, workflows: workflows, healthFailed: true, now: now) == .stale)
        #expect(LabOverview(health: health, workflows: workflows, healthFailed: false,
                            now: now.addingTimeInterval(600)) == .stale)
    }

    @Test(arguments: MetricWindow.allCases)
    func historicalPointsAreNotLive(window: MetricWindow) {
        let old = MetricSeries(labels: ["host": "Media"], points: [
            .init(date: now.addingTimeInterval(-window.step), value: 0.98)
        ])
        let history = HealthHistory(window: window, cpu: [old], lastRefreshedAt: now)
        #expect(history.currentHosts.first?.isReporting == false)
        #expect(history.peak(.cpu) == nil)
        #expect(history.cpu.first?.latest == 0.98)
    }
}

extension OverviewTests {
    @Test func independentWidgetCache() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = HealthCache(fileURL: directory.appendingPathComponent("health.json"))
        cache.save(health)
        let widget = HealthSnapshot(services: health.services, lastRefreshedAt: now.addingTimeInterval(60))
        cache.servicesOnly.save(widget)
        #expect(cache.load() == health)
        #expect(cache.latestForWidget() == widget)
        var refreshed = health
        refreshed.lastRefreshedAt = now.addingTimeInterval(120)
        cache.save(refreshed)
        #expect(cache.latestForWidget() == refreshed)
    }

    @Test func requestCounts() throws {
        let data = Data("""
        [{"id":1,"category":"pending","status":1,"media":{"status":2}},
         {"id":2,"category":"processing","status":2,"is4k":true,"media":{"status":5,"status4k":3}},
         {"id":3,"category":"ready","status":2,"media":{"status":5}},
         {"id":4,"category":"issue","status":2,"media":{"status":7}},
         {"id":5,"category":"issue","status":4,"media":{"status":5}},
         {"id":6,"category":"unknown","status":99}]
        """.utf8)
        let requests = try JSONDecoder().decode([SeerrRequest].self, from: data)
        #expect(SeerrRequest.summary(requests) == "1 pending · 1 processing · 1 ready · 2 need attention · 1 unknown")
        #expect(requests.filter(SeerrRequestStatusFilter.issues.includes).map(\.id) == [4, 5])
    }
}

extension OverviewTests {
    @Test func contextualStatus() {
        let host = HostHealth(host: "Media", memoryUsedFraction: 0.92, rootDiskUsedFraction: 0.5, cpuUsedFraction: 0.81)
        #expect(host.pressureDetail == "CPU 81% (warning at 75%) · Memory 92% (critical at 90%)")
        #expect(LabOverview.host(host, 1).headline == "Media needs attention")
        #expect(LabOverview.stale.headline == "Health data out of date")
    }

    @Test func pressureDetailExplainsDiskAndLoad() {
        let host = HostHealth(host: "Media", load1: 8, memoryUsedFraction: 0.79, rootDiskUsedFraction: 0.8)
        #expect(host.pressureDetail == "Root disk 80% (warning at 80%) · 1-minute load 8.00 (critical at 8.00)")
        #expect(HostHealth(host: "Media", load1: 3.9, cpuUsedFraction: 0.74).pressureDetail.isEmpty)
        #expect(HostHealth(host: "Media").pressureDetail.isEmpty)
    }

    @Test func featuredWorkflowPriority() {
        var snapshot = workflows
        #expect(snapshot.featuredWorkflow == nil)
        func row(_ workflow: DispatchableWorkflow, _ offset: TimeInterval) -> RunRow {
            RunRow(workflow: workflow, run: WorkflowRunSummary(
                identifier: 1, status: .succeeded, url: URL(fileURLWithPath: "/"),
                startedAt: now.addingTimeInterval(offset), finishedAt: nil))
        }
        snapshot.runRows = [row(.update, -30), row(.clean, -10)]
        #expect(snapshot.featuredWorkflow?.workflow == .clean)
        snapshot.runRows.append(RunRow(workflow: .update, status: .queued, run: nil))
        #expect(snapshot.featuredWorkflow?.status == .queued)
        snapshot.runRows.append(RunRow(workflow: .terraform, status: .awaitingApproval, run: nil))
        #expect(snapshot.featuredWorkflow?.workflow == .terraform)
    }
}
