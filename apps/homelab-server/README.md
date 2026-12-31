# Homelab server

> The self-hosted Go service for [Homelab iOS](../homelab-ios/README.md).

The server handles Authelia login and calls the configured services. iOS
keeps the existing native screens. The macOS app continues to use its own
clients. The repository's MIT license applies.

## Setup

1. Copy `config.example.yml` to `config.yml`. Set `server.url` to the public
   HTTPS origin with no trailing slash or path. Set `auth.issuer` to the
   Authelia HTTPS origin. Set distinct user and admin group names.
2. In Authelia register a confidential OIDC client matching `auth.client_id`
   with the authorization code grant, response type `code`, S256 PKCE,
   scopes `openid profile groups offline_access` and refresh token grants, and the exact redirect URI
   `https://homelab.example.org/v1/callback` on your server origin. Include
   the user's groups in UserInfo. Store the hashed client secret in Authelia.
3. Enable the addons you need. Set their origins to addresses reachable
   **from the container**. Compose provides only the Homelab server. Join
   your services' network or use routable origins. Use HTTPS across untrusted
   networks. Remove the sample layout to generate defaults for the enabled subset.
4. Supply secrets through Docker environment variables. The server never
   reads secrets from YAML. Give UID 65532 read access to the configuration.
5. Check the configuration and start the service from this directory.

```sh
docker compose build
docker compose run --rm homelab -check
docker compose up -d
curl --fail http://127.0.0.1:8080/v1/bootstrap
```

Bootstrap should return version 1 and the issuer. Put a TLS reverse proxy in
front of port 8080 with WebSocket support and Authorization forwarding.
Allow the service to handle its own login. A second browser login wall on
the API prevents native requests. Keep query strings and credentials out
of proxy logs. Enter the HTTPS server URL on the phone.

| Docker variable | Required for |
|---|---|
| AUTHELIA_CLIENT_SECRET | OIDC client secret in plaintext |
| GITHUB_TOKEN | GitHub addon, restricted to the configured repository |
| QBITTORRENT_API_KEY | qBittorrent WebUI API key |
| SONARR_API_KEY | Searching for series with Sonarr |
| RADARR_API_KEY | Searching for films with Radarr |
| HOMELAB_EVENTS_TOKEN | Accepting events for the Home feed |

GitHub requires Actions read/write, pull request read/write and contents
write for the supported operations. Use protected branches and environments.
The server uses a single GitHub identity. Seerr and Plex use the signed-in
person's linked sessions, retained in device Keychain. Configure both for
the full media experience. Plex library requests target the configured server.

## Observability

The server writes JSON logs to stdout; Alloy collects the Docker stream in
Loki under `{container="homelab-server"}`. Request logs contain the registered
route pattern, method, status and elapsed time. Provider failures include the
addon and a safe failure category; Plex library failures also include the
failed stage. The server does not log request URLs, query strings, headers,
credentials, response bodies, identities or upstream error text. Successful
bootstrap probes are omitted from logs. To investigate the recent additions
error, retry it and look for `plex library operation failed`; `stage` identifies
identity, authorization or arrivals, while `category` and `upstream_status`
help distinguish connectivity, access and response failures.

Prometheus metrics are served separately on container port 9090 at `/metrics`,
not on the app listener or Traefik route. The Homelab deployment publishes it
on the Docker host's LAN address at port 8794, without authentication; restrict
that host port to trusted monitoring networks. Prometheus scrapes the service
entry every 60 seconds. Compose publishes the port on localhost for inspection.
Useful queries include:

```promql
up{job="homelab-server"}
sum by (route, status) (rate(homelab_http_requests_total[5m]))
sum by (addon, outcome) (rate(homelab_upstream_requests_total[5m]))
histogram_quantile(0.95, sum by (le, route) (rate(homelab_http_request_duration_seconds_bucket[5m])))
```

The metrics also include Go runtime and process metrics. Request labels use
registered route patterns, not user-supplied paths. WebSocket request duration
covers the lifetime of the connection. Check Prometheus Targets for the
`homelab-server` job and Grafana Explore for the Loki stream after deployment.
A request that never reaches the server cannot appear in these logs.

The image publish and infrastructure workflows run independently. If the
infrastructure update runs before the new image is published, the scrape will
remain down until Update Homelab is run again after publication, as described
below.

## Access

Members of either configured group can use monitoring, media and downloads.
**This includes deletion and queue-wide actions** where the upstream account
permits them. Only admins can dispatch or cancel workflows and squash merge
pull requests. Other users cannot sign in. Placement controls visibility only.

Group names must match Authelia exactly. Membership in both groups grants
admin access. The Homelab deployment uses the following settings.

```yaml
auth:
  issuer: https://auth.example.org
  client_id: homelab
  groups:
    user: suskins_users
    admin: suskins_admin
```

The app and its read-only widget
share a rotating OIDC refresh grant. The first request after an hour
refreshes the grant and reloads group membership. Temporary provider failures
block access until revalidation succeeds. Revocation, refresh expiry or a
changed client secret requires a new login. Sign-out revokes both local
sessions when the server is reachable.

Compose and Ansible mount a private directory at `HOMELAB_STATE_DIR`.
The server encrypts session records using a key derived from the client
secret and deployment identity. Use a strong, unique random client secret.
Without a state directory the server keeps sessions in memory only.

A second private directory at `HOMELAB_DATA_DIR` holds the Home feed's
database. Without it the server has no feed and no `homelab.events` view.

### Homelab deployment

Publish Homelab server tests and publishes the backend to GHCR on changes
to this directory or its publishing workflow on main. It tags the image
with the commit SHA and `main`. You can also run it manually on main.

Update Homelab runs independently. Ansible pre-pulls
`ghcr.io/bensuskins/homelab-server:main` using the Docker host's existing
registry access. The package must be readable anonymously or the host must
already have access. The update workflow does not receive a package token.

Publish the first image before deploying. A mixed infrastructure and backend
change can start Update Homelab before publication finishes. In that case it
can deploy the previous image or fail on the first installation. Run Update
Homelab again after publication to pick up the new image. Server-only pushes
do not run Update Homelab.

The private Traefik route is `https://homelab.suskins.co.uk`. Gatus checks
`/v1/bootstrap`. No public DNS entry is needed.

Add these three entries to the encrypted Ansible vault before merging the
deployment. The service and Authelia client are always registered.

- `AUTHELIA_HOMELAB_OIDC_SECRET` holds a strong random client secret. Ansible
  supplies the same raw value to the Homelab container and the pinned
  Authelia client configuration, as it does for Grafana and Gatus.
- `HOMELAB_GITHUB_TOKEN` grants repository-scoped access as described above.
- `QBITTORRENT_API_KEY` grants access to the shared queue.
- `SONARR_API_KEY` and `RADARR_API_KEY` grant full control of those products. Only administrators reach them.

`HOMELAB_EVENTS_TOKEN` is optional. Until it is in the vault, the server runs
and accepts no events. See [Home feed](#home-feed).

Do not remove Vault keys as a way of stopping a running container. Remove
the service registration through a reviewed change and revoke credentials.

## Layout

Each enabled addon contributes named views. Omitting tabs or widgets selects
defaults for that surface. An empty widget list disables widget readings.
The iOS widget gallery itself is static. Built-in screens retain native
ordering. Home remains available for account access.

```yaml
layout:
  tabs:
    home:
      - view: media.my_requests
        options: {limit: 4, hide_when_empty: true}
      - view: homelab.summary
      - view: homelab.events
    deployments: [github.workflows, github.run_history, github.pull_requests]
    health: [prometheus.services, prometheus.hosts, loki.logs]
    media: [media.discovery, media.requests, media.recently_added, media.downloads]
  widgets: [github.status, github.pull_requests, prometheus.health]
```

The sample configuration lists every built-in placement. Each view declares
its supported options in the corresponding package under `addons/`. Limits range from 1 to
100. Invalid options, unavailable views and duplicate placements fail startup.
`homelab.summary` replaces `github.activity` and `prometheus.summary`, which no
longer exist. Remove those two from a layout before updating.

## Home feed

`homelab.events` is the server's own view. It lists what happened, newest
first, from a SQLite file that keeps every event. Services on the home network
report events as they happen; the server never polls for them. Everyone who can
sign in sees every event.

| Event | Reported by | Row |
|---|---|---|
| Media requested | Seerr | One per request |
| Media available | Seerr | One per request |
| Deployment | GitHub Actions | One per run, updated when it finishes |

A row that changes moves to the top. A repeated message changes nothing.

Messages go to `POST /v1/events/{addon}` with
`Authorization: Bearer <HOMELAB_EVENTS_TOKEN>`. Use a long random token, such as
the output of `openssl rand -hex 32`. The route needs no public address.

**Seerr.** In Settings, Notifications, Webhook, enter
`http://<server>:<port>/v1/events/seerr` as the webhook URL and
`Bearer <token>` as the authorization header. Keep the default JSON payload.
Select Request Pending Approval, Request Automatically Approved and Request
Available. The Test button checks the address and token without adding a row.
Seerr sends each message once, so an event is lost if the server is down.

**GitHub Actions.** Update Homelab, Terraform and Clean Homelab use the
[report-deployment action](../../.github/actions/report-deployment/action.yml)
from the self-hosted runner. Add the token as the repository secret
`HOMELAB_EVENTS_TOKEN`. The action retries for about a minute, which covers the
server restarting. A workflow never fails because the server is unreachable.

`GET /v1/events` returns 30 events and a `next` cursor. Pass the cursor as
`before` to get the following page. New arrivals don't shift later pages.

## Adding an addon

Add a package under `addons/` and register its definition in
[`addons/registry.go`](addons/registry.go). Registration order sets the
default order of views. The executable injects this registry into
`gateway.Load`. Each load creates fresh definitions. Tests can supply a function returning only
the definitions under test. Declare the ID, views and secret environment variable
in `addon.Definition`. Use `addon.Service` for a service with an origin or
decode typed settings with `addon.Decode` as the GitHub addon does.

Use `addon.Options{"limit": addon.Limit, "hide_when_empty": addon.Boolean}`
on a view to opt into the shared parsers. A custom parser can validate a
value and return its normalized public representation. Layout handles
placement and delegates option validation to the view.

To add rows to the Home feed, set `Definition.Events`. Register each event type
with its SF Symbol, and supply a function that reads an incoming message and
returns the events in it. Give an event the same key each time to update its
row. The app draws whatever the server sends, so a new type needs no app update.

Each operation declares a Go HTTP method and route, its audience and a
handler. The handler receives a connection with its own origin, secret and
HTTP transport. Use `Members` for app operations, `MembersAndWidgets` for
widget reads and `Administrators` for GitHub writes. An unspecified audience
denies access. Include only safe metadata in `Integration.Public`.

For a new tab, provide a tab ID and a `View.Components` function. It receives
the addon connection and normalized placement options. Return ordered
`addon.Component` values with a label and detail for a value row, or a label,
symbol and tone for the same status pill used by Seerr. The
[custom tab test](internal/gateway/sdk_test.go) demonstrates registration
and delivery through the real HTTP handler. New bespoke renderers need native
code. Addons are trusted code compiled into the server.

## Development

Run `go test -race ./...`, `go vet ./...` and `go build ./cmd/homelab`.
Run `go run ./cmd/homelab -config config.yml -check` to validate without
contacting providers. The optional Docker build secret `build_ca` accepts a
trusted CA bundle for module downloads behind an enterprise proxy.

The gateway registers routes at startup. The session service uses Authelia
and encrypted file storage through separate interfaces. The manifest carries
navigation, placements and public addon settings. Plex selects the configured library and builds arrivals
and watch history. Prometheus and Loki generate queries from metric IDs and
filters. The server builds dashboards, streams log entries, calculates
transfer progress and applies queue commands. GitHub recovery uses the device's own grant.

### Home and the widgets

`internal/home` puts the summary of every subject on one screen, `GET /v1/home`. A
subject implements `home.Source`, next to its own pages, and joins the list in
`addons/registry.go`. The first one with an alert gives Home its headline. Each has
eight seconds to answer. While a product is away, Home shows its last known tiles
and everything else as usual.

`GET /v1/widgets/{deployments,health,pulls}` describes a widget in all of its sizes.
Only these three routes accept the widget's own credential, besides the manifest.

### Deployments

`internal/deployments` decides which workflows can start, which pull requests can
merge and how soon to look again. It remembers a workflow that was started until
the new run shows up. Its `Forge` port is for a product that hosts the code, and
`addons/github` implements it. `GET /v1/deployments` returns the screen and
`GET /v1/deployments/pulls/{number}` one pull request. Administrators get actions
to start, cancel and merge. An action with `authorize` asks for Face ID first.

### Logs

`internal/logs` takes a line apart and finds its level, time, message and fields.
Its `Source` port is for a product that collects logs, and `addons/loki` implements
it. `GET /v1/logs` returns the Logs screen for a `window`, `host`, `container`,
`level` and `search`. `GET /v1/logs/live` takes the same query over a WebSocket. It
sends the whole list first, and then the new rows with updated counts.

### Media

`internal/media` holds the rules for media and declares a port for each job a
product does, such as `DownloadClient`. A product's addon implements the port.
`internal/media/httpapi` turns the result into screens under `/v1/media`, with
the wording, buttons and confirmations already decided. Set `Area: "media"` on
a view that describes the subject and not the product. Lint stops the rules
from importing HTTP, JSON or an addon, and a test stops them naming a product.
`apps/homelab-ios/check-design.sh` does the same for the app.

The controls come from `sdk/screen`. An action holds a label and either a path
to post to or a confirmation with further actions, so a new button needs no app
update. A failed request returns a `message` to show.

`GET /v1/media/downloads` returns the Downloads screen. If speed limits can't be
read within three seconds, it returns the queue with a notice. Rows have readable
names, and carry the release's own name and the exact figures for a second look.

`GET /v1/media/activity` heads the Media tab with a row each for downloads and
requests. A row whose product is slow or unavailable only loses its count.

`GET /v1/media/library` lists recent additions, with their artwork under
`/library/artwork/{id}`. `GET /v1/media/sign-in` describes the sign-in, `POST`
starts one and `GET /sign-in/{id}` returns a token once the person approves it.
The phone keeps that token and sends it as `X-Homelab-Library`.

Each media addon hands its adapter to `media.Products` when it is mounted, and
shares one `addon.Area` that owns the routes. A route whose product is not
enabled returns 404.

### Catalogue and requests

`GET /v1/media/discover` lists the films and series to browse, each row with the path
that fills it. `/search`, `/genres` and `/match` return titles the same way.
`GET /v1/media/titles/{kind}/{id}` returns a whole title page: details, the state of
a request, the form for making one and the actions for managing it. Both forms post
`{quality, seasons}` to the path they carry. `GET /v1/media/requests` returns a page
of requests, grouped by what is left to do, with its filters and a summary for the
Home tile. Every page has the same groups in the same order, so the app can join them.

`POST /v1/media/session` swaps a sign-in token for a catalogue session. The phone
keeps the session and sends it as `X-Homelab-Media`. The server returns the header
again whenever the session is renewed. A 401 with `signIn` set means that the person
has to sign in to media again, not to Homelab.

`GET /v1/media/discover/suggestions` uses up to three seeds each from recent watch
history and from the viewer's 100 most recent requests. The server removes
duplicates, watched titles, requests and titles already in either quality.
It reserves up to eight less widely reviewed titles for Hidden gems when
at least three qualify. Without a library, requests still supply suggestions.

The server rechecks access on writes. Deleting a title requires its current record ID
and removes linked files before clearing the record.

### Search

Administrators see "Find a copy" on a title page. `Searcher` is its port, with one
adapter for films and one for series. `GET /v1/media/titles/{kind}/{id}/search`
returns that page, and its buttons post to `/v1/media/search/{kind}/{record}`,
with `/seasons/{season}` or `/episodes/{episode}` for part of a series.

A search runs in the background, so the answer is a `screen.Progress`. The app loads
its `next` path until there isn't one, and the last message says how many releases
were sent for download. A season search skips episodes that Sonarr doesn't monitor;
a search for a single episode doesn't.

"Choose a release" lists every release on offer, with the reasons that Sonarr or Radarr
would reject it. That search asks every indexer and can take over a minute, so
`media.ReleaseSearches` runs it in the background and keeps the results in memory for
30 minutes, which is as long as they can be downloaded. A restart loses them. Sending
a release for download works the same way. "Block" deletes a download, adds its
release to the blocklist and starts a new search.

Releases that the product would turn down are listed apart from the rest.

Administrators also see finished downloads that Sonarr or Radarr couldn't add to the
library, at the top of the Downloads screen, with the reasons and the same Block
button. One that matches no title has no button, because no search could replace it.

### Testing addons

[The addon contract suite](internal/gateway/addons_test.go) runs the same
requests through the gateway with in-memory providers and over local HTTP.
Wrap an integration with `addontest.Bind` before mounting routes. Use
`Switch.Swap` to replace its transport during a test. Each operation keeps
its starting transport until it completes. A swap that changes route patterns
or audiences fails. These controls are only wired into tests.
