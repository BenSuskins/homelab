import Foundation
import Testing
@testable import HomelabCore

@Suite("Metric window")
struct MetricWindowTests {
    @Test("every window samples a chartable number of points")
    func windowsProduceSaneStepCounts() {
        for window in MetricWindow.allCases {
            let points = window.duration / window.step
            // Enough to show shape, few enough that a phone renders it and
            // Prometheus is not asked for thousands of samples.
            #expect(points >= 100)
            #expect(points <= 200)
        }
    }

    @Test("the rate interval is always several steps wide")
    func rateIntervalsCoverTheStep() {
        // `rate()` over a window narrower than the scrape interval returns
        // nothing at all, which shows up as an empty chart rather than an error.
        #expect(MetricWindow.hour.rateInterval == "2m")
        #expect(MetricWindow.week.rateInterval == "1h")
    }
}

@Suite("Health history")
struct HealthHistoryTests {
    private func series(host: String, values: [Double]) -> MetricSeries {
        MetricSeries(
            labels: ["host": host],
            points: values.enumerated().map { index, value in
                MetricPoint(
                    date: Date(timeIntervalSince1970: 1_757_779_200 + Double(index) * 60),
                    value: value
                )
            }
        )
    }

    private var history: HealthHistory {
        HealthHistory(
            window: .sixHours,
            cpu: [series(host: "Media", values: [0.2, 0.95]), series(host: "Docker", values: [0.1, 0.3])],
            memory: [series(host: "Media", values: [0.5, 0.62])],
            disk: [series(host: "Monitoring", values: [0.4, 0.44])],
            load: [series(host: "Media", values: [1.0, 1.5])]
        )
    }

    @Test("lists every host that reported anything, from any query")
    func unionsHosts() {
        #expect(history.hosts == ["Docker", "Media", "Monitoring"])
    }

    @Test("builds the current rows from the last point of each line")
    func derivesCurrentHosts() {
        let hosts = history.currentHosts

        #expect(hosts.map(\.host) == ["Docker", "Media", "Monitoring"])
        // The tile and the chart beside it are the same fetch, so they cannot
        // disagree about what the current number is.
        #expect(hosts[1].cpuUsedFraction == 0.95)
        #expect(hosts[1].memoryUsedFraction == 0.62)
        #expect(hosts[1].load1 == 1.5)
        // Absent, not zero.
        #expect(hosts[1].rootDiskUsedFraction == nil)
        #expect(hosts[0].memoryUsedFraction == nil)
    }

    @Test("names the worst host for a status strip")
    func findsPeak() {
        let peak = history.peak(.cpu)

        #expect(peak?.host == "Media")
        #expect(peak?.value == 0.95)
    }

    @Test("colours a host by the worst thing it is doing")
    func derivesSeverity() {
        let hosts = history.currentHosts

        // 95% CPU is critical even though this host's memory is fine.
        #expect(hosts[1].severity == .critical)
        #expect(hosts[0].severity == .nominal)
    }

    @Test("thresholds follow the dashboard ladder")
    func thresholdLadder() {
        #expect(MetricKind.memory.severity(for: 0.5) == .nominal)
        #expect(MetricKind.memory.severity(for: 0.85) == .warning)
        #expect(MetricKind.memory.severity(for: 0.95) == .critical)
        #expect(MetricKind.memory.severity(for: 0.8) == .warning)
        #expect(MetricKind.memory.severity(for: 0.9) == .critical)
        #expect(MetricKind.load.severity(for: 1) == .nominal)
        #expect(MetricKind.load.severity(for: 9) == .critical)
    }

    @Test("formats fractions as percentages and load as a number")
    func formatsReadings() {
        #expect(MetricKind.cpu.format(0.951) == "95%")
        #expect(MetricKind.load.format(1.5) == "1.50")
    }

    @Test("a host with no numbers is not reporting")
    func detectsSilentHost() {
        #expect(HostHealth(host: "Ghost").isReporting == false)
        #expect(HostHealth(host: "Media", load1: 0.2).isReporting)
    }
}

@Suite("Health snapshot")
struct HealthSnapshotTests {
    @Test("lists the services that are down")
    func listsDownServices() {
        let snapshot = HealthSnapshot(services: [
            ServiceHealth(name: "plex", host: "Media", isUp: true),
            ServiceHealth(name: "sonarr", host: "Media", isUp: false),
            ServiceHealth(name: "grafana", host: "Monitoring", isUp: true),
            ServiceHealth(name: "loki", host: "Monitoring", isUp: true),
        ])

        #expect(snapshot.downServices.map(\.name) == ["sonarr"])
    }
}
