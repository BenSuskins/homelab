data "cloudflare_zone" "pubgolf" {
  filter = {
    name = "pubgolf.me"
  }
}

# Proxied CNAMEs pointing at the apex. Add a subdomain by extending the set.
resource "cloudflare_dns_record" "pubgolf_apex_cnames" {
  for_each = toset(local.public_web["pubgolf.me"].dns_enabled ? local.public_web["pubgolf.me"].cnames : [])

  zone_id = data.cloudflare_zone.pubgolf.zone_id
  name    = each.value
  type    = "CNAME"
  content = "pubgolf.me"
  proxied = true
  ttl     = 1
}

resource "cloudflare_dns_record" "pubgolf_google_verification" {
  zone_id = data.cloudflare_zone.pubgolf.zone_id
  name    = "pubgolf.me"
  type    = "TXT"
  content = "\"google-site-verification=kgHV8yKJS6iaORrmVm2wiE_KXhPPECZZ85KYBh_UQ-8\""
  proxied = false
  ttl     = 3600
}
