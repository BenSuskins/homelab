import Foundation

/// The two writes that target a workflow. Modelling them as data rather than as
/// closures keeps the typed-throws signature on `perform` unambiguous.
private enum WorkflowWrite {
    case dispatch
    case cancel(runIdentifier: Int)
}

extension AppState {
    /// Triggers fire without a confirmation dialog. The guard against a stray
    /// double-click is that the button is disabled while a run is open, backed
    /// by concurrency groups on the workflows themselves.
    ///
    /// On iOS a biometric prompt sits in front of it instead — not as a
    /// confirmation, but because the credential is on a device other people can
    /// pick up. `AlwaysAuthorised` makes that a no-op everywhere else.
    public func trigger(_ workflow: DispatchableWorkflow) async {
        guard canTrigger(workflow) else { return }
        markBusy(workflow: workflow, true)
        defer { markBusy(workflow: workflow, false) }
        guard await authorise("Run \(workflow.displayName) Homelab") else { return }
        await perform(.dispatch, on: workflow)
    }

    public func cancel(_ workflow: DispatchableWorkflow) async {
        guard canCancel(workflow), let identifier = snapshot.row(for: workflow)?.run?.identifier
        else { return }
        markBusy(workflow: workflow, true)
        defer { markBusy(workflow: workflow, false) }
        guard await authorise("Cancel \(workflow.displayName) Homelab") else { return }
        await perform(.cancel(runIdentifier: identifier), on: workflow)
    }

    /// Squash, always: one commit on `main` per pull request, which is one
    /// Update Homelab run, which is one line in the deploy log.
    public func merge(_ pullRequest: PullRequestSummary) async {
        guard pullRequest.canMerge, !busyPullRequests.contains(pullRequest.number) else { return }
        markBusy(pullRequest: pullRequest.number, true)
        defer { markBusy(pullRequest: pullRequest.number, false) }
        guard await authorise("Squash merge #\(pullRequest.number) — this deploys") else { return }

        do {
            try await client.squashMerge(pullRequestNumber: pullRequest.number)
            Diagnostics.shared.record(DiagnosticEvent(feature: .github, operation: .pullRequest, outcome: .success))
        } catch {
            actionFailure = error
            record(error)
            return
        }
        actionFailure = nil
        // The merge pushes to main, which starts Update Homelab — refresh so the
        // run appears, and re-pace the loop now that something is active. The
        // history goes with it, so the new run shows up in its own chart rather
        // than two minutes later.
        invalidateHistory()
        await refresh()
        restartPolling()
    }

    /// A refusal is a decision, not a failure: the user cancelled the prompt, so
    /// the app says nothing and does nothing.
    private func authorise(_ reason: String) async -> Bool {
        await writeAuthorisation.authorise(reason: reason)
    }

    private func perform(_ write: WorkflowWrite, on workflow: DispatchableWorkflow) async {
        markBusy(workflow: workflow, true)
        defer { markBusy(workflow: workflow, false) }

        do {
            switch write {
            case .dispatch:
                let previousID = snapshot.row(for: workflow)?.run?.identifier
                try await client.dispatch(workflow)
                Diagnostics.shared.record(DiagnosticEvent(feature: .github, operation: .deployment, outcome: .success))
                pendingDispatches[workflow] = PendingDispatch(
                    previousRunIdentifier: previousID,
                    requestedAt: Date()
                )
                // The dispatch endpoint returns 204, not a run. Display queued
                // immediately rather than the stale successful run.
                var pendingSnapshot = snapshot
                pendingSnapshot.runRows = pendingSnapshot.runRows.map { row in
                    row.workflow == workflow
                        ? RunRow(workflow: workflow, status: .queued, run: nil)
                        : row
                }
                snapshot = pendingSnapshot
                cache.save(pendingSnapshot)
            case .cancel(let runIdentifier):
                try await client.cancelRun(identifier: runIdentifier)
                Diagnostics.shared.record(DiagnosticEvent(feature: .github, operation: .deployment, outcome: .success))
            }
        } catch {
            actionFailure = error
            record(error)
            return
        }

        actionFailure = nil
        invalidateHistory()
        await refresh()
        restartPolling()
    }
}
