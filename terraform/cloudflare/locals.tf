locals {
  public_web = jsondecode(file("${path.module}/public-web.json"))

  # Single source of truth for every managed zone. Rulesets, zone settings and
  # other per-zone resources fan out over this map with for_each, so the two
  # zones can never drift apart.
  zones = {
    suskins = {
      zone_id           = data.cloudflare_zone.suskins.zone_id
      hostname          = "suskins.co.uk"
      redirect_www      = contains(local.public_web["suskins.co.uk"].cnames, "www")
      allowed_countries = ["GB", "FR"]
    }
    pubgolf = {
      zone_id           = data.cloudflare_zone.pubgolf.zone_id
      hostname          = "pubgolf.me"
      redirect_www      = true
      allowed_countries = ["GB", "FR"]
    }
  }
}
