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

## Pub Golf public access

`pubgolf.me` reaches the Docker host through a Cloudflare Tunnel, not through
Traefik or a router port. Terraform owns the tunnel, its routes and its DNS
records in `terraform/cloudflare/tunnel_pubgolf.tf`. The `pubgolf-tunnel`
container connects it. `pubgolf.suskins.co.uk` stays private.

The Pub Golf containers can reach the internet and each other, but cannot open
connections to the home network, other containers or the Docker host.
`config/pubgolf/isolation.nft` holds the rules. Check them on the Docker host with
`sudo nft list table inet pubgolf_isolation`.

**pubgolf.me shows Cloudflare error 1033**

The tunnel exists but no container is connected. Check that
`PUBGOLF_TUNNEL_TOKEN` is in the Ansible vault, run Update Homelab, then check the
`pubgolf-tunnel` logs. The token is on the tunnel's page in the Cloudflare
dashboard. Treat it as a secret, because anyone who has it can receive Pub Golf's
traffic.

**Take Pub Golf private again**

Remove the `cloudflare_dns_record.pubgolf_tunnel` resource and
`pubgolf-tunnel` from `group_vars/docker.yml`.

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
