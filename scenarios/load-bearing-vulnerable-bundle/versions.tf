terraform {
  required_version = ">= 1.10"

  # Configured per-account via backend.hcl (see backend.hcl.example);
  # `up.sh` wires it in. `terraform init -backend=false` works offline.
  backend "s3" {}

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}
