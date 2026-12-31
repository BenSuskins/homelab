variable "cloudflare_api_token" {
  description = "Cloudflare API token with DNS and Cloudflare Tunnel edit permissions"
  type        = string
  sensitive   = true
}
