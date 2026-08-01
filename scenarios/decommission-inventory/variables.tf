variable "region" {
  type    = string
  default = "us-east-1"
}

variable "instance_type" {
  type        = string
  default     = "t3.micro"
  description = "Instance type for the one Terraform-managed 'current production' anchor. The out-of-band orphans (see up.sh) are seeded at t3.micro regardless of this value."
}
