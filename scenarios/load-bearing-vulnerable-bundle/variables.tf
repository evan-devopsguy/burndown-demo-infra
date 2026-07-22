variable "region" {
  type    = string
  default = "us-east-1"
}

variable "initial_ami_id" {
  type        = string
  description = "AMI id the SSM pointer starts at — bake images/contoso-golden with bundle_mode=full and pass that id. Later flips happen out-of-band via scripts/roll-ami.sh."
}

variable "instance_type" {
  type    = string
  default = "t3.medium"
}

variable "health_check_grace_period" {
  type        = number
  default     = 420
  description = "Windows instances take several minutes to boot; the replace loop only reads clearly on camera once the grace period is realistic."
}
