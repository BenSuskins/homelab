# Publishes Pub Golf from the docker host without opening a router port. The
# pubgolf-tunnel container connects out to Cloudflare with this tunnel's token.
resource "cloudflare_zero_trust_tunnel_cloudflared" "pubgolf" {
  account_id = data.cloudflare_zone.pubgolf.account.id
  name       = "pubgolf"
  config_src = "cloudflare"
}

# Send only the game API to the backend. Its metrics, health and Swagger pages
# sit outside /api/v1, so they stay private.
resource "cloudflare_zero_trust_tunnel_cloudflared_config" "pubgolf" {
  account_id = data.cloudflare_zone.pubgolf.account.id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.pubgolf.id

  config = {
    ingress = [
      {
        hostname = "pubgolf.me"
        path     = "^/api/v1/"
        service  = "http://pubgolf-backend:8080"
      },
      {
        hostname = "pubgolf.me"
        service  = "http://pubgolf-frontend:3000"
      },
      {
        service = "http_status:404"
      },
    ]
  }
}

# These records bypass Traefik, so they do not belong in public-web.json. The
# redirect rule answers www at the edge, but it needs a proxied record to run.
resource "cloudflare_dns_record" "pubgolf_tunnel" {
  for_each = toset(["pubgolf.me", "www.pubgolf.me"])

  zone_id = data.cloudflare_zone.pubgolf.zone_id
  name    = each.value
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.pubgolf.id}.cfargotunnel.com"
  proxied = true
  ttl     = 1
}
