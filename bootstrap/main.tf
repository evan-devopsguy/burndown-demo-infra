# bootstrap — the one permanently-standing stack: the Terraform state bucket
# every scenario keeps its state in. Uses local state itself (gitignored);
# apply once per account, note the bucket-name output, and feed it to each
# scenario's backend.hcl.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

variable "region" {
  type    = string
  default = "us-east-1"
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      project   = "burndown"
      scenario  = "bootstrap"
      ephemeral = "false"
    }
  }
}

# Random suffix keeps the bucket name globally unique without putting the
# account id in a name that could end up on camera.
resource "random_id" "suffix" {
  byte_length = 4
}

resource "aws_s3_bucket" "tfstate" {
  bucket = "burndown-demo-tfstate-${random_id.suffix.hex}"
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "state_bucket" {
  value       = aws_s3_bucket.tfstate.bucket
  description = "Feed this to every scenario's backend.hcl"
}
