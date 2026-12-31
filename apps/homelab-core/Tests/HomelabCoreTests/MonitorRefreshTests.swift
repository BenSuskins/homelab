import Foundation
import Testing
@testable import HomelabCore

@MainActor
@Suite("Monitor refresh")
struct MonitorRefreshTests {
#if !os(iOS)
    @Test("the launch refresh loads every screen without opening its tab")
    func sessionRefreshLoadsEveryScreen() async {
        let endpoint = FakeMonitoring()
        await endpoint.gate.open()
        let session = Session(
            configuration: .macOS,
            tokens: InMemoryTokenStore(token: "test-token"),
            cache: SnapshotCache(fileURL: URL.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")),
            healthMonitor: HealthMonitor(provider: endpoint),
            transport: FakeTransport()
        )
        await session.restore()
        await session.refresh()

        #expect(session.appState?.snapshot.lastRefreshedAt != nil)
        #expect(session.healthMonitor.snapshot.lastRefreshedAt != nil)
    }

#endif

    @Test("a Health pull waits for the current refresh")
    func healthPullWaits() async {
        let endpoint = FakeMonitoring()
        let monitor = HealthMonitor(provider: endpoint)
        await checkOverlappingRefresh(gate: endpoint.gate) {
            await monitor.refresh()
            return monitor.snapshot.lastRefreshedAt
        }
    }

    @Test("a window change during a Health refresh loads the selected window")
    func healthKeepsLatestWindow() async {
        let endpoint = FakeMonitoring()
        let monitor = HealthMonitor(provider: endpoint)
        let first = Task { await monitor.refresh() }
        await endpoint.gate.waitUntilEntered()
        var selection: Task<Void, Never>?
        await withCheckedContinuation { started in
            selection = Task { @MainActor in
                started.resume()
                await monitor.select(.hour)
            }
        }
        await endpoint.gate.open()
        await first.value
        await selection?.value

        #expect(monitor.history.window == .hour)
        #expect(monitor.failure == nil)
    }

    private func checkOverlappingRefresh(
        gate: RequestGate,
        refresh: @escaping @MainActor () async -> Date?
    ) async {
        let first = Task { await refresh() }
        await gate.waitUntilEntered()
        var returnedBeforeData = false
        var second: Task<Void, Never>?
        await withCheckedContinuation { started in
            second = Task { @MainActor in
                started.resume()
                returnedBeforeData = await refresh() == nil
            }
        }
        await gate.open()
        _ = await first.value
        await second?.value
        #expect(returnedBeforeData == false)
    }
}

private actor FakeMonitoring: HealthProviding {
    let gate = RequestGate()

    func dashboard(_ window: MetricWindow) async throws -> HealthDashboard {
        await gate.wait()
        return try await DemoMonitoring().dashboard(window)
    }
}
