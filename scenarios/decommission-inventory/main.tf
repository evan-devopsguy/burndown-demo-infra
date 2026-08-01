# decommission-inventory — ep4 scenario root ("decommission as remediation";
# later reused for "inactive isn't abandoned").
#
# Terraform manages exactly one instance here: a small "current production"
# anchor, tagged the way a real service should be. Everything else a scanner
# will find in this account is seeded out-of-band by up.sh — stopped,
# years-old-looking manual launches that `terraform destroy` cannot see and
# cannot clean up. That gap is the point: the orphans are identified with
# scripts/inventory.sh, proven safe with scripts/safety-sweep.sh, and removed
# with scripts/decommission.sh, not with Terraform.

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      project   = "burndown"
      scenario  = "decommission-inventory"
      ephemeral = "true"
    }
  }
}

locals {
  name = "dinv"
}

# ------------------------------------------------------------------ network --

data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_vpc" "this" {
  cidr_block           = "10.43.0.0/16"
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

# Shared by the production anchor and, out-of-band, by every seeded orphan
# (up.sh reads its id from outputs.tf) — a real account rarely gives manual
# launches their own security group, they land in whatever already exists.
resource "aws_security_group" "instances" {
  name_prefix = "${local.name}-instances-"
  vpc_id      = aws_vpc.this.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    create_before_destroy = true
  }
}

# --------------------------------------------------------------------- iam --

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  name_prefix        = "${local.name}-"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}

# Session Manager access for on-camera archaeology — no RDP, no SSH keys.
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "this" {
  name_prefix = "${local.name}-"
  role        = aws_iam_role.instance.name
}

# --------------------------------------------------------- the contrast anchor --

# Latest Amazon Linux — the "current production" instance is patched and
# properly tagged on purpose, so it reads as the opposite of every orphan
# up.sh seeds next to it.
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_instance" "production" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public[0].id
  vpc_security_group_ids = [aws_security_group.instances.id]
  iam_instance_profile   = aws_iam_instance_profile.this.name

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 8
  }

  tags = {
    Name      = "${local.name}-production"
    Project   = "core-platform"
    Owner     = "platform-team"
    ManagedBy = "terraform"
  }
}
