# UniFi blocks a new zone from every other local zone until a policy allows it, so
# Smart to Home needs no rule. The original network stays in the built-in Internal
# zone.

data "unifi_firewall_zone" "servers" {
  name = "Internal"
}

data "unifi_firewall_zone" "gateway" {
  name = "Gateway"
}

resource "unifi_firewall_zone" "home" {
  name        = "Home"
  network_ids = [unifi_network.home.id]
}

resource "unifi_firewall_zone" "smart" {
  name        = "Smart"
  network_ids = [unifi_network.smart.id]
}

resource "unifi_firewall_policy" "home_to_servers" {
  name                 = "Home to servers"
  action               = "ALLOW"
  protocol             = "all"
  create_allow_respond = true

  source = {
    zone_id         = unifi_firewall_zone.home.id
    matching_target = "ANY"
  }

  destination = {
    zone_id         = data.unifi_firewall_zone.servers.id
    matching_target = "ANY"
  }
}

resource "unifi_firewall_policy" "home_to_smart" {
  name                 = "Home to smart devices"
  action               = "ALLOW"
  protocol             = "all"
  create_allow_respond = true

  source = {
    zone_id         = unifi_firewall_zone.home.id
    matching_target = "ANY"
  }

  destination = {
    zone_id         = unifi_firewall_zone.smart.id
    matching_target = "ANY"
  }
}

resource "unifi_firewall_policy" "home_assistant" {
  for_each = {
    home  = unifi_firewall_zone.home.id
    smart = unifi_firewall_zone.smart.id
  }

  name                 = "Home Assistant to ${each.key}"
  action               = "ALLOW"
  protocol             = "all"
  create_allow_respond = true

  source = {
    zone_id         = data.unifi_firewall_zone.servers.id
    matching_target = "IP"
    ips             = [var.home_assistant_ip]
  }

  destination = {
    zone_id         = each.value
    matching_target = "ANY"
  }
}

# Temporary. Phones and laptops share the original network until they move to Home,
# and their apps still need to reach smart devices. Remove this once they have moved.
resource "unifi_firewall_policy" "original_network_to_smart" {
  name                 = "Original network to smart devices (temporary)"
  action               = "ALLOW"
  protocol             = "all"
  create_allow_respond = true

  source = {
    zone_id         = data.unifi_firewall_zone.servers.id
    matching_target = "ANY"
  }

  destination = {
    zone_id         = unifi_firewall_zone.smart.id
    matching_target = "ANY"
  }
}

locals {
  smart_to_servers = {
    dns     = { name = "DNS", ip = var.docker_host_ip, protocol = "tcp_udp", port = "53" }
    display = { name = "the e-ink display server", ip = var.docker_host_ip, protocol = "tcp", port = "8085" }
    plex    = { name = "Plex", ip = var.mediaserver_ip, protocol = "tcp", port = "32400" }
  }
}

resource "unifi_firewall_policy" "smart_to_servers" {
  for_each = local.smart_to_servers

  name                 = "Smart devices to ${each.value.name}"
  action               = "ALLOW"
  protocol             = each.value.protocol
  create_allow_respond = true

  source = {
    zone_id         = unifi_firewall_zone.smart.id
    matching_target = "ANY"
  }

  destination = {
    zone_id            = data.unifi_firewall_zone.servers.id
    matching_target    = "IP"
    ips                = [each.value.ip]
    port               = each.value.port
    port_matching_type = "SPECIFIC"
  }
}

# Every zone can reach the router for DHCP. Smart devices do not need its admin
# page or SSH.
resource "unifi_firewall_policy" "smart_to_router_admin" {
  name     = "Block smart devices from router admin"
  action   = "BLOCK"
  protocol = "tcp"

  source = {
    zone_id         = unifi_firewall_zone.smart.id
    matching_target = "ANY"
  }

  destination = {
    zone_id            = data.unifi_firewall_zone.gateway.id
    matching_target    = "ANY"
    port               = "22,80,443,8443"
    port_matching_type = "SPECIFIC"
  }
}
