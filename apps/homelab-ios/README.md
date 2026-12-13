# Homelab (iOS)

Home, Deployments, Health and Media share one app. Home shows the first
actionable problem, then workflow activity and personal media requests. Approvals come first, followed by active runs and then the most recent result.
A failed refresh immediately marks the previous reading as old. Otherwise
Home and the widgets mark readings stale after ten minutes.

- **Deployments** combines workflow actions, run history and pull requests.
- **Health** groups services, host charts and logs. Only readings at the end
  of a chart window count toward current host status.
- **Media** supports discovery, search, requests and recent arrivals.
  Home counts each loaded personal request once, using its requested quality.
- **Account** — behind the avatar in the top right, on every screen. Sign-out
  lives here rather than under the deploy buttons.

Nothing on any screen is a system list or a form. The palette, the type scale
and the spacing come from `HomelabCore/Design`, shared with the widgets so the
two cannot drift.

All four screens refresh on launch and return from the background. Pull to
refresh also works on an empty screen. Each pull waits for fresh data, including
any window or filter change that occurs during the request.

## What it needs before it will run

1. **A GitHub OAuth app.** <https://github.com/settings/developers> → New OAuth
   App → tick **Enable Device Flow**. Put the client ID in
   `HomelabConfiguration.iOS`, in the shared package. There is no client secret
   and no server: that is why device flow was chosen. The sign-in
   button stays disabled until you replace the placeholder.
2. **An Apple Developer Programme membership**, for the App Group and a
   provisioning profile that lasts a year rather than a week.
3. **Tailscale on the device**, for Health and logs. Runs and pull
   requests work from anywhere.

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

The two share `HomelabCore` — domain types, `GitHubClient`, `StatusSnapshot`,
`AppState`, `Session`, the polling schedule — and they share the sign-in flow
and the OAuth client too. Two things still differ:

- **Writes are behind Face ID.** Trigger, cancel and merge all deploy. Reads are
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

Out of the box they render from the cache the app writes while it is
foregrounded, because the app and the extension are separate app IDs and the
extension cannot read the app's Keychain item. They are therefore only as fresh
as your last visit, and say so with a clock glyph.

To let them fetch on their own, add a `keychain-access-groups` entitlement of
`$(AppIdentifierPrefix)co.uk.suskins.Homelab` to both targets and set the
literal team-prefixed value in `HomelabConfiguration.iOS.keychainAccessGroup`.
Either way they stay ambient indicators, not alerts — iOS decides when a
timeline actually refreshes.

Service health is the exception that cannot fetch at all most of the time:
Prometheus is tailnet-only, so that widget is drawing what the app last read
unless the phone happens to be on the tailnet when iOS wakes it. The widget
keeps service-only results separate from the app’s full host readings.

## The Health tab

Reads Prometheus directly on `192.168.0.203:9090` over the tailnet, not through
`prometheus.suskins.co.uk`, which sits behind Authelia. Service state comes from
`gatus_results_endpoint_success` — the same series the `gatus-endpoint-down`
alert rule uses — and the host charts from `node_*`.

Charts retain older samples when a host stops reporting.
The window picker owns the Prometheus `step` and `rate()` interval for each
span, so a 7-day chart is not sampled as if it were an hour.

It groups by the Host Label, never `instance`, and never uses `up` for liveness,
because those series are Remote-Written by Alloy and produce no `up`.

GitHub remains available when the phone cannot reach Prometheus.

## Logs under Health

Reads container logs from Loki directly on `192.168.0.203:3100` over the
tailnet. It supports a one-hour history by default, host and container filters,
and an explicit live-tail mode. Loki receives the same Friendly Name `host`
label that Prometheus uses. The viewer does not include host journal logs.

Lines are read apart by `LogRecord`, because `loki.source.docker` ships
container stdout verbatim — there is no level label to read, and every container
writes its own format. Three shapes are recognised: JSON, logfmt, and plain
text with a leading timestamp and a bracketed level. From whichever it is, the
row shows the level, the timestamp the container wrote, the message, and the
remaining fields as chips; the rest is one tap away on the detail sheet, which
also carries the raw line in case the parse got something wrong.

A level the line declared (`level=warn`, `"severity":"ERROR"`, a leading
`[info]`) is treated differently from one guessed out of the words in the line:
the detail sheet says which it is, and only a declared level is safe to filter
on. Nothing is ever dropped for being misclassified — the level filter narrows
what is shown, and the counts on the chips say what it is narrowing from.

Two things about this screen were broken and are worth not re-breaking:

- The unfiltered selector is `{container=~".+"}`. `URLComponents.queryItems`
  does not escape `+`, and Go's `url.ParseQuery` reads a bare `+` as a space, so
  Loki was being asked for `{container=~". "}` and answering — correctly — with
  nothing. Both clients now build their query strings through `QueryEncoding`.
- `/loki/api/v1/tail` answers with `{"streams": [...]}`, not the `status`/`data`
  envelope the query endpoints use. Decoding a tail frame as a query response
  fails on every frame, which is what made Live light up and show nothing.

### Request progress

Pull to refresh Media, the request list or an individual requested title.
When Seerr includes queue data, request posters and details show the transfer
stage and, where sizes are known, the percentage of queued bytes downloaded.
The figure covers the current queue for the requested quality and seasons.
A downloaded file can still be waiting for library import. Only a single
downloading item with a reported time remaining gets an ETA.

This uses the existing Seerr session. No additional server, API keys or
background polling are required. Without queue data, request and availability
badges remain available.

### Downloads

After the [private API route](../../docs/TROUBLESHOOTING.md#qbittorrent-downloads) is
deployed, connect to the LAN or its Tailscale subnet route. Open Media →
Downloads. In qBittorrent → Options → WebUI → Authentication, use the copy
button for the API key. Paste the complete key into Downloads and tap Connect.
Never paste the key into a URL, issue or log.

Opening Downloads removes old cookie and password entries. The app verifies
queue access before saving the key in device-only Keychain. Each request uses
the X-API-Key header. Disconnect removes the local key. To revoke the key on
the server, rotate it in qBittorrent and update any other clients sharing it.

If an action fails, check the
queue before trying again. The queue includes all torrents visible to the
signed-in qBittorrent account, including other users' downloads.

The queue refreshes every eight seconds while visible. A Seerr label reflects
the last matching personal request reading, not proof of a successful import.
Retry asks stalled trackers to reannounce or rechecks files on errors.
Removing a torrent keeps files unless you separately confirm deletion.

#### Queue and speed controls

Pause all and Resume all ask for confirmation. They apply to the whole
qBittorrent server, including seeds. Resume all also restarts torrents
that were paused individually. Removal is always limited to one torrent.

Turtle mode switches to qBittorrent's alternative speed limits. Tap Download
or Upload to change that direction for the active profile in KiB/s. Enter
0 for unlimited. Switching profiles preserves each profile's settings.
If a schedule switches profiles during editing, reopen the editor to check
the active limits before saving.

The private Traefik router needs the six transfer endpoints for these speed
controls. The queue and bulk controls still work if limits are unavailable.
