variable "unifi_api_url" {
  description = "UniFi console address, without a path"
  type        = string
  default     = "https://192.168.0.1"
}

variable "unifi_api_key" {
  description = "API key created on the UniFi console"
  type        = string
  sensitive   = true

  # A missing GitHub secret arrives as an empty string rather than an error.
  validation {
    condition     = length(trimspace(var.unifi_api_key)) > 0
    error_message = "unifi_api_key must be set (GitHub secret UNIFI_API_KEY)."
  }
}

variable "docker_host_ip" {
  description = "Host running AdGuard Home and the e-ink display server; matches docker_ip in group_vars/all.yml"
  type        = string
  default     = "192.168.0.202"
}

variable "mediaserver_ip" {
  description = "Host running Plex; matches mediaserver_ip in group_vars/all.yml"
  type        = string
  default     = "192.168.0.201"
}

variable "home_assistant_ip" {
  description = "Home Assistant, the only server that starts connections to other networks"
  type        = string
  default     = "192.168.0.205"
}
