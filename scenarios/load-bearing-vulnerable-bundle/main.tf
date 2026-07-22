# load-bearing-vulnerable-bundle — ep3 scenario root.
#
# A Windows ASG behind an ALB, booting from a golden image whose vendor
# bundle contains both a scanner-flagged legacy DLL and the PowerShell
# module the boot chain needs to fetch its TLS certificate. Delete the
# whole bundle from the image and every new instance fails its health
# check; the ASG replaces them forever.

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      project   = "burndown"
      scenario  = "load-bearing-vulnerable-bundle"
      ephemeral = "true"
    }
  }
}

locals {
  name = "lbvb"
}

# ------------------------------------------------------------------ network --

data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_vpc" "this" {
  cidr_block           = "10.42.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = local.name }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = local.name }
}

resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.this.id
  cidr_block              = cidrsubnet(aws_vpc.this.cidr_block, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true

  tags = { Name = "${local.name}-public-${count.index}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = { Name = "${local.name}-public" }
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# ----------------------------------------------------- the secret at boot --

resource "tls_private_key" "demo" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "demo" {
  private_key_pem = tls_private_key.demo.private_key_pem

  subject {
    common_name  = "demo.internal.contoso.example"
    organization = "Contoso Ltd. (demo)"
  }

  validity_period_hours = 24 * 90
  allowed_uses          = ["server_auth"]
}

resource "aws_secretsmanager_secret" "tls_cert" {
  name_prefix             = "${local.name}/tls-cert-"
  recovery_window_in_days = 0 # demo account: destroy must be able to re-create immediately
}

resource "aws_secretsmanager_secret_version" "tls_cert" {
  secret_id     = aws_secretsmanager_secret.tls_cert.id
  secret_string = tls_self_signed_cert.demo.cert_pem
}

data "aws_iam_policy_document" "read_cert" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.tls_cert.arn]
  }
}

# --------------------------------------------------------- the ami pointer --

resource "aws_ssm_parameter" "ami" {
  name = "/burndown/${local.name}/ami"
  type = "String"
  # Launch templates only resolve:ssm: parameters declared as AMI pointers.
  data_type = "aws:ec2:image"
  value     = var.initial_ami_id

  # Rolls flip this pointer out-of-band (scripts/roll-ami.sh); Terraform
  # must not put it back.
  lifecycle {
    ignore_changes = [value]
  }
}

# -------------------------------------------------------------- the service --

module "service" {
  source = "../../modules/asg-service"

  name                      = local.name
  vpc_id                    = aws_vpc.this.id
  subnet_ids                = aws_subnet.public[*].id
  ami_ssm_parameter         = aws_ssm_parameter.ami.name
  instance_type             = var.instance_type
  health_check_grace_period = var.health_check_grace_period

  attach_extra_instance_policy = true
  extra_instance_policy_json   = data.aws_iam_policy_document.read_cert.json

  user_data = templatefile("${path.module}/userdata.ps1.tpl", {
    secret_id = aws_secretsmanager_secret.tls_cert.name
  })
}
