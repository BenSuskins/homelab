# HomelabCore

The shared package contains domain types, the Homelab server API, the
rendered snapshots and the polling schedule. iOS sends requests to the
signed-in server, including artwork and live logs. Direct GitHub access is
available for Actions recovery. The desktop monitoring adapter lives in
`HomelabMenuBarCore`.

Tests inject `ServerTransport`, `HealthProviding` and `LogsProviding` to
exercise the server response formats without provider credentials.

```bash
swift test        # or `make test-core` from ../homelab-menubar
```

Consumed by [`../homelab-menubar`](../homelab-menubar) (macOS) and
[`../homelab-ios`](../homelab-ios), both by relative path.

## The seam

`GitHubClient` builds a `GitHubRequest` — a method, a path, some fields, or a
GraphQL query — and hands it to a `GitHubTransport`. It has no idea which one.

```
GitHubClient
     ↓ GitHubRequest
GitHubTransport            ← the only impure thing on this path
     └─ URLSessionTransport (both: bearer token from the Keychain)
     ↓ Data
GitHubClient               ← decodes, maps onto domain types
     ↓ WorkflowRunSummary / PullRequestSummary
AppState                   ← @Observable, owns the polling loop
     ↓ StatusSnapshot      ← immutable; also what gets cached to disk
the views
```

`StatusSnapshot` answers every question a view can ask — what colour a row is,
whether its button is enabled, what the subtitle says — so the views hold no
logic and the logic needs no view to test. It was `MenuSnapshot` while there was
only a menu.

Tests fake the transport, which means decoding, mapping and snapshot
construction all run for real. The only thing stubbed is the network.

## Why pull requests go over GraphQL

Five of the six calls are plain REST paths. `openPullRequests()` is not, and it
is worth knowing why before anyone "simplifies" it: **REST's `/pulls` list
endpoint does not return `mergeable`.** It exists only on the single-PR
endpoint, computed lazily. Switching to REST would quietly lose the field
`PullRequestSummary.canMerge` is built on and offer merge buttons that fail.

GraphQL returns it as `MERGEABLE`/`CONFLICTING`/`UNKNOWN`, which is exactly what
`MergeReadiness` decodes, and `gh api graphql` issues the same query, so both
transports get identical bytes.

## Platform boundaries

Nothing here imports AppKit, `ServiceManagement`, or `Process`. Three things are
protocols precisely so the platform-specific half can live in the app target:

| Protocol | macOS | iOS |
|---|---|---|
| `LoginItemControlling` | `LoginItemService` (`SMAppService`) | `UnsupportedLoginItemService` |
| `WriteAuthorising` | `AlwaysAuthorised` | `BiometricWriteAuthorisation` |
| `FailureNotifying` | `FailureNotifier` | `SilentFailureNotifier` |

`GitHubTransport` was the fourth, with `GhCommandTransport` on macOS. Both apps
now use `URLSessionTransport` and a device-flow token, so the protocol has one
production implementation and exists for the fake.

`FailureNotifying` carries a deliberate asymmetry: the concrete
`FailureNotifier` lives in the macOS target even though `UserNotifications`
compiles on iOS. A backgrounded iOS app is suspended before its polling loop
can detect failures, so its notifier would never fire.
