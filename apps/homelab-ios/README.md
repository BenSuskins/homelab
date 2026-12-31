# Homelab (iOS)

Home, Deployments, Health and Media share one app. Home shows the first
actionable problem, then the summary tiles and a feed of deployments and the
whole household's media requests, newest first. The feed loads older events as
you scroll. Its rows are read-only, and the server supplies their wording, icon
and colour.
A failed refresh immediately marks the previous reading as old. Otherwise
Home and the widgets mark readings stale after ten minutes.

- **Deployments** combines workflow actions, run history and pull requests.
- **Health** groups services, host charts and logs. Only readings at the end
  of a chart window count toward current host status.
- **Media** supports discovery, search, requests and recent arrivals.
  Home's Media requests tile shows how many requests you have made, and the
  most pressing status among the latest 100.
- **Account** — behind the avatar in the top right, on every screen. Sign-out
  lives here rather than under the deploy buttons.

Nothing on any screen is a system list or a form. The palette, the type scale
and the spacing come from `HomelabCore/Design`, shared with the widgets so the
two cannot drift.

All four screens refresh on launch and return from the background. Pull to
refresh also works on an empty screen. Each pull waits for fresh data, including
any window or filter change that occurs during the request.

## What it needs before it will run

Set up the [Homelab server](../homelab-server/README.md). Enter its HTTPS
origin and complete Authelia sign-in in the system browser. A physical device
needs an Apple development team and a provisioning profile for the App Group.
Explore demo requires no server.

Admins can connect a personal GitHub account in Profile → GitHub Actions
recovery. Forks should configure their own device-flow OAuth client ID in
`HomelabConfiguration.iOS`. During an outage, recovery checks the configured
workflows against GitHub and reads the latest run. Enter optional inputs as
a JSON object of strings. Confirm before dispatch. Check status again if a
response is lost. A failed backend write is never automatically replayed.
GitHub controls direct access independently of Authelia. Revoke repository
permissions separately when removing an operator.

## Build

```bash
cd ../homelab-menubar
make ios-build       # xcodebuild against the simulator SDK (compile only)
```

Or just open `Homelab.xcodeproj`, set your team on both targets, and run.

The project file is **committed and is the source of truth** — change targets in
Xcode, not in a spec. It was XcodeGen-generated and gitignored to begin with,
until Xcode Cloud turned out to need a project it can find by scanning the
repository; the spec seeded this one and was then deleted.

There is no `make ios-test`. Every testable decision lives in `HomelabCore` and
is covered by `make test-core`; this target is views and wiring, so a clean
compile is what there is to prove.

## How it differs from the macOS app

The two share HomelabCore models and polling logic. iOS authenticates with
Authelia through the backend. macOS keeps its existing GitHub sign-in.

- **GitHub writes are behind Face ID.** Trigger, cancel and merge all deploy. Reads are
  not gated — a status glance should not cost a prompt.
- **There are no notifications.** A backgrounded iOS app is suspended within
  seconds, so the polling loop stops and a local notification could only fire
  while you were already looking at the app. The widgets are the ambient signal
  instead, and they are *not* an alerting mechanism: iOS treats the refresh
  interval as a hint and may honour it hours late.

## The widgets

Three of them, each in the gallery under its own name:

| Widget | Shows | Families |
|---|---|---|
| Workflows | The three Run Rows and the worst of them | small, medium, large, circular, rectangular, inline |
| Service health | How many endpoints are up, and which are not | small, medium, rectangular, inline |
| Pull requests | Open count, how many are ready, the top three | small, medium, rectangular, inline |

The GitHub widgets share one App Group snapshot, so every refresh writes back both the runs
and the pull requests — a fetch that saved only its own half would delete the
other widget's data.

Widgets use a separate read-only credential in the shared App Group
Keychain. When it is unavailable, enabled widgets fall back to shared
snapshots. Service-only results stay separate from full host readings.

## The Health tab

The backend queries the configured Prometheus origin. Service state comes from
`gatus_results_endpoint_success` — the same series the `gatus-endpoint-down`
alert rule uses — and the host charts from `node_*`.

Charts retain older samples when a host stops reporting.
The app sends the chosen time window to `GET /v1/health` and draws the page
that comes back. The server decides the wording, the thresholds, the numbers
and the tones, in `internal/health`. Home and the widget still work out their
own summary from the older `/v1/addons/prometheus` readings.

## Deployments

The app draws `GET /v1/deployments` and posts the path of a button to use it.
The server decides which buttons a person gets, what Face ID says and how soon to
refresh. Home and the widgets still read the older `/v1/addons/github` summaries.

## Logs under Health

The app sends every choice to `GET /v1/logs` and draws the page that comes back:
the host, container, range, level and search. `GET /v1/logs/live` is a WebSocket.
Its first message holds the whole list and later ones only what is new, with the
number of rows to keep. The server reads the lines apart in `internal/logs`,
because the collector ships what each container writes and adds no level.

A row shows the level, the time that the container wrote and the message. The
detail sheet holds the fields, the labels and the raw line, in case the server
read it wrongly. It also says whether the line declared its level or the server
inferred it.

### Request progress

Pull to refresh Media, the request list or an individual requested title.
When the catalogue includes queue data, request posters and details show the transfer
stage and, where sizes are known, the percentage of queued bytes downloaded.
The figure covers the current queue for the requested quality and seasons.
A downloaded file can still be waiting for library import. Only a single
downloading item with a reported time remaining gets an ETA.

This uses the existing media sign-in. No additional server, API keys or
background polling are required. Without queue data, request and availability
badges remain available.

### Downloads

Enable the qBittorrent addon and set QBITTORRENT_API_KEY on the server.
Open Media → Downloads. Everyone with app access shares the configured
queue and can manage downloads. Rotate the key on the server as needed.

If an action fails, check the
queue before trying again. The queue includes all torrents visible to the
signed-in qBittorrent account, including other users' downloads.

The queue refreshes every eight seconds while visible. A library label reflects
the last matching personal request reading, not proof of a successful import.
Retry asks stalled trackers to reannounce or rechecks files on errors.
Removing a torrent keeps files unless you separately confirm deletion.

#### Queue and speed controls

Pause all and Resume all ask for confirmation. They apply to the whole
qBittorrent server, including seeds. Resume all also restarts torrents
that were paused individually. Removal is always limited to one torrent.

The server sends this screen's buttons, wording and confirmations. The app draws
them and posts the chosen action back.

Turtle mode switches to qBittorrent's alternative speed limits. Tap Download
or Upload to change that direction for the active profile in KiB/s. Enter
0 for unlimited. Switching profiles preserves each profile's settings.
If a schedule switches profiles during editing, reopen the editor to check
the active limits before saving.

The server needs access to the transfer endpoints for these speed
controls. The queue and bulk controls still work if limits are unavailable.
