# Family archive

The family archive runs on the Docker host and is reachable at
[family-archive.suskins.co.uk](https://family-archive.suskins.co.uk) from the LAN
or Tailscale only. There are no app accounts. Anyone able to reach the app can
view, edit, and export the archive.

## First deployment

1. Merge [the House Hacks image workflow PR #26](https://github.com/BenSuskins/house-hacks/pull/26)
   and wait for the **Family archive checks** workflow's main-branch publish
   job to publish `ghcr.io/bensuskins/family-archive:latest`.
2. Keep the GHCR package private. The Docker host needs credentials with pull
   access to that package. If its existing root Docker credentials cannot pull
   it, put a `read:packages` token for an account with package access in the
   existing Ansible vault as `FAMILY_ARCHIVE_GHCR_TOKEN`. Set
   `FAMILY_ARCHIVE_GHCR_USERNAME` if that account is not BenSuskins.
3. Merge the homelab PR. The normal **Update Homelab** workflow pre-pulls the
   image, starts the container and renders Traefik, Homepage and Gatus
   configuration. Do not forward port 8792 or add public DNS or a tunnel.
4. Verify the tree and `/healthz` on the LAN/Tailscale. From outside both
   networks confirm the archive is unreachable before adding real records.

The server binds its backend to the Docker host's LAN address, not every
interface. Traefik serves the user-facing address with TLS and the existing
private-network allowlist, without Authelia. The existing AdGuard wildcard DNS
rewrite serves the hostname. There are no Cloudflare, router or tailnet-policy
changes.

SQLite and original photos/documents are stored in
`/home/docker/server-docker/family-archive` on the Docker host. Back up that
directory with the app stopped, or use the app's portable export. Recreating
the container does not delete the directory. Use the standard reviewed
homelab deployment workflow for changes or rollback.
