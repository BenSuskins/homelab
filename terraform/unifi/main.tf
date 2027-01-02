terraform {
  required_version = ">= 1.10"

  required_providers {
    unifi = {
      source = "ubiquiti-community/unifi"
      # Pinned exactly because the provider is pre-1.0 and minor releases change
      # behaviour. Read its changelog before bumping it.
      version = "0.70.2"
    }
  }

  backend "s3" {
    bucket = "homelab-terraform-state"
    key    = "unifi/terraform.tfstate"

    # Cloudflare R2 endpoint — replace <ACCOUNT_ID> with your Cloudflare account ID
    endpoints = {
      s3 = "https://5f5532f14ac2515183403022a0148383.r2.cloudflarestorage.com"
    }

    region                      = "auto"
    skip_credentials_validation = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
    skip_s3_checksum            = true
    use_path_style              = true
    use_lockfile                = true
  }
}

provider "unifi" {
  api_url        = var.unifi_api_url
  api_key        = var.unifi_api_key
  allow_insecure = true
}
