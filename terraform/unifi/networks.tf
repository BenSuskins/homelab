# The original network (192.168.0.0/24) holds the servers and is deliberately not
# managed here. The runner that applies this configuration sits on it, so a bad
# change to it could cut Terraform off from the router. WAN, Wi-Fi, switch ports
# and per-device network overrides are also set by hand in UniFi.

resource "unifi_network" "home" {
  name               = "Home"
  vlan               = 20
  subnet             = "192.168.20.1/24"
  setting_preference = "manual"

  dhcp_server = {
    enabled = true
    start   = "192.168.20.10"
    stop    = "192.168.20.254"
    dns = {
      enabled = true
      servers = [var.docker_host_ip]
    }
  }

  ipv6 = {
    interface_type = "none"
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "unifi_network" "smart" {
  name               = "Smart"
  vlan               = 30
  subnet             = "192.168.30.1/24"
  setting_preference = "manual"

  # Addresses below .100 are left for fixed reservations, which Home Assistant
  # needs for devices it reaches by address.
  dhcp_server = {
    enabled = true
    start   = "192.168.30.100"
    stop    = "192.168.30.254"
    dns = {
      enabled = true
      servers = [var.docker_host_ip]
    }
  }

  ipv6 = {
    interface_type = "none"
  }

  lifecycle {
    prevent_destroy = true
  }
}
