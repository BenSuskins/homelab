import Foundation
import Testing
@testable import HomelabCore

@Suite("Run history")
struct RunHistoryTests {
    private func run(
        _ identifier: Int,
        _ status: RunStatus,
        minutes: Double,
        startedAt: Date = Date(timeIntervalSince1970: 1_757_779_200)
    ) -> WorkflowRunSummary {
        WorkflowRunSummary(
            identifier: identifier,
            status: status,
            url: URL(string: "https://github.com/BenSuskins/homelab/actions/runs/\(identifier)")!,
            startedAt: startedAt,
            finishedAt: status.isOpen ? nil : startedAt.addingTimeInterval(minutes * 60)
        )
    }

    @Test("judges only the runs that reached a verdict")
    func judgesCompletedRuns() {
        let history = RunHistory(workflow: .update, runs: [
            run(5, .running, minutes: 1),
            run(4, .succeeded, minutes: 4),
            run(3, .failed, minutes: 2),
            run(2, .cancelled, minutes: 1),
            run(1, .succeeded, minutes: 3),
        ])

        // Running is not a verdict, and a run somebody stopped is not evidence
        // about the workflow either way — so neither moves the pass rate.
        #expect(history.judged.count == 3)
        #expect(history.successCount == 2)
        #expect(history.failureCount == 1)
        #expect(history.successRate == 2.0 / 3.0)
    }

    @Test("no history is not a perfect record")
    func emptyHistoryHasNoRate() {
        // Nil rather than 1.0, so "never run" and "never failed" stay
        // distinguishable on a screen that colours one of them green.
        #expect(RunHistory(workflow: .clean, runs: []).successRate == nil)
    }

    @Test("charts oldest first, which is the direction a chart reads")
    func barsAreChronological() {
        let history = RunHistory(workflow: .update, runs: [
            run(3, .failed, minutes: 2),
            run(2, .succeeded, minutes: 3),
            run(1, .succeeded, minutes: 4),
        ])

        #expect(history.bars.map(\.identifier) == [1, 2, 3])
        #expect(history.bars.map(\.index) == [0, 1, 2])
        #expect(history.bars.last?.status == .failed)
        // An open run has no duration and would draw as a bar of zero.
        #expect(history.bars.allSatisfy { $0.duration > 0 })
    }

    @Test("an open run is excluded from the bars entirely")
    func openRunsAreNotBars() {
        let history = RunHistory(workflow: .update, runs: [
            run(2, .running, minutes: 0),
            run(1, .succeeded, minutes: 3),
        ])

        #expect(history.bars.count == 1)
        #expect(history.latest?.status == .running)
    }
}

@Suite("Activity history")
struct ActivityHistoryTests {
    private func run(_ identifier: Int, _ status: RunStatus, ago: TimeInterval) -> WorkflowRunSummary {
        let started = Date().addingTimeInterval(-ago)
        return WorkflowRunSummary(
            identifier: identifier,
            status: status,
            url: URL(string: "https://example.invalid/\(identifier)")!,
            startedAt: started,
            finishedAt: started.addingTimeInterval(120)
        )
    }

    @Test("pools every workflow's verdicts into one rate")
    func poolsSuccessRate() {
        let history = ActivityHistory(histories: [
            RunHistory(workflow: .update, runs: [
                run(1, .succeeded, ago: 3_600),
                run(2, .failed, ago: 7_200),
            ]),
            RunHistory(workflow: .clean, runs: [run(3, .succeeded, ago: 10_000)]),
        ])

        #expect(history.successRate == 2.0 / 3.0)
    }

    @Test("interleaves workflows into one timeline, newest first")
    func buildsTimeline() {
        let history = ActivityHistory(histories: [
            RunHistory(workflow: .update, runs: [run(1, .succeeded, ago: 60)]),
            RunHistory(workflow: .terraform, runs: [run(2, .failed, ago: 30)]),
            RunHistory(workflow: .clean, runs: [run(3, .succeeded, ago: 900)]),
        ])

        #expect(history.timeline.map(\.run.identifier) == [2, 1, 3])
        #expect(history.timeline.first?.workflow == .terraform)
    }
}
