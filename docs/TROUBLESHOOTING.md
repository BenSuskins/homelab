# Troubleshooting

## Deployment

**Private routes or Authelia stop working after a Traefik update**

Before the cutover, put a dedicated `TRAEFIK_CLOUDFLARE_DNS_API_TOKEN` in the
Ansible vault used by the deployment workflow. Give it Zone Read and DNS Edit
permissions for `suskins.co.uk`. Verify its permissions and DNS challenge access
before merging. The generated certificate covers the apex and wildcard; it does
not publish private services in DNS. Traefik persists its ACME account and
certificate in `traefik/acme/acme.json`. Back up this file as a secret.

Check the Traefik logs for ACME errors. Check the certificate presented for both
`hub.suskins.co.uk` and `authelia.suskins.co.uk` from a LAN device. Check a
Tailscale client as well. Private routes allow the connection's source address
in `traefik_private_networks`; forwarded headers do not grant access. The current
subnet router uses source NAT, so its LAN address is allowed by that network.
Confirm the actual source address after any network or router change.

Before merging, test the public routes externally and inspect the router's port
forwards. Docker publishes service ports independently of Traefik; the Traefik
allowlist does not protect those ports. Confirm that no private backend port is
reachable from the internet. Test a private hostname from outside, including a
request with a forged forwarding header, and confirm it is rejected.

For rollback, revert the change and use the reviewed deployment workflow. Keep
the previous local wildcard and Authelia certificate files until the new
certificate, public routes, LAN access, and Tailscale access have passed their
checks. Do not delete ACME state during rollback.

**The deployment reports that public DNS and Traefik routes disagree**

Set `public: true` on a proxied service only when it is intended to be public.
Add or remove its DNS name in `terraform/cloudflare/public-web.json` as well.
List edge redirects or other names that do not route through Traefik as
`non_route_hosts`. Review Terraform's plan before applying DNS changes.

## qBittorrent Downloads

Update the iOS client to the API key build before switching the private route.
The old password login will return to Authelia. Traefik only checks the format
of the X-API-Key header. **qBittorrent must validate the actual key.** Use a
version supporting API keys and disable Web UI authentication exemptions for
the proxy and its LAN subnet. This also protects direct access to port 9091.

HTTPS terminates at Traefik. The API key travels over HTTP from there to the
media server on port 9091. Use only on a trusted LAN. Do not log request headers.
No public DNS or port forwarding changes are needed.

After deployment, verify these behaviours.

- Browser access and requests without a key still require Authelia, including
  the old password login path. Only the Downloads methods and paths with a
  key-shaped header qualify for the private API route.
- On the LAN or Tailscale subnet route, connect from Media → Downloads using
  the current key copied from qBittorrent WebUI. Confirm the queue loads.
  A redirect to Authelia on a keyed request indicates a route mismatch.
- The private hostname remains inaccessible outside the trusted network.

If anonymous access is possible, disable the API exception through a reviewed
change and correct Web UI authentication. Reverting to the previous router
alone restores the broader password-login exception.

## iOS diagnostics and media monitoring

In the iOS app, open Profile → Diagnostics after reproducing a problem. The
history can be reviewed, shared as JSON, or cleared. The app and its widgets
share up to 500 recent events on the device. Events contain fixed feature,
operation and outcome categories, timestamps, and sometimes HTTP status or
elapsed time. Repeated identical consecutive events are suppressed for 30
seconds. Credentials, addresses, request content, user identifiers, media titles
and raw errors are not included. No events are uploaded automatically. System
crash reports remain controlled by iOS settings. An empty history can also mean
that the shared App Group storage was unavailable.

For “Could not load recent additions from Plex”, reproduce with Retry and check
Plex discovery and connection events. Timeout or network suggests checking the
phone's connectivity to the Plex server and Plex's advertised connections; TLS
indicates a certificate or secure-connection problem; HTTP 401/403 suggests an
access issue; decoding indicates an unexpected Plex response. These categories
do not by themselves establish the root cause. The phone discovers the user's
servers through Plex and contacts them directly, so a failure before reaching a
server will not appear in Seerr's Docker logs. The app tries Plex connection
candidates in order and may report a failed attempt before a later one works.

On the monitoring host, Prometheus scrapes Gatus and Traefik using the generated
service configuration. Gatus probes Plex `/identity` and the Seerr service;
its results and Traefik's request metrics show server-side availability and
traffic. Alloy sends host and container resource metrics to Prometheus and
collects Docker stdout/stderr into Loki, including Seerr's console output. In
Grafana Explore, select Loki and use `{container="seerr"}` for Seerr's Docker
logs. Traefik access logs are written to its host-mounted `traefik/logs` files,
not Docker stdout; the existing Docker log collector does not collect those
files. Seerr also keeps rotating application logs under its mounted config
folder. Treat those files as sensitive and do not share them without review.

After deployment, check Prometheus Targets for Gatus and Traefik and query
`gatus_results_endpoint_success`, Traefik request metrics and container metrics.
The existing Grafana scrape-target-down and Gatus endpoint-down rules cover
scrape and probe failures. These checks do not show phone-side requests that
never arrive. Seerr does not have a configured native Prometheus scrape target;
these are service, proxy and container signals, not Seerr application metrics.
