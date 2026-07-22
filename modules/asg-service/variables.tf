variable "name" {
  type        = string
  description = "Name prefix for every resource in this service."
}

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  type        = list(string)
  description = "Public subnets (>= 2 AZs) for the ALB and the instances."
}

variable "ami_ssm_parameter" {
  type        = string
  description = "Name of the SSM parameter holding the current AMI id. The launch template resolves it at instance launch, so rolls are a pointer flip + instance refresh — no Terraform involved."
}

variable "user_data" {
  type        = string
  description = "Raw user_data content (e.g. an EC2Launch v2 <powershell> block)."
}

variable "instance_type" {
  type    = string
  default = "t3.medium"
}

variable "min_size" {
  type    = number
  default = 2
}

variable "max_size" {
  type    = number
  default = 4
}

variable "desired_capacity" {
  type    = number
  default = 2
}

variable "health_check_grace_period" {
  type        = number
  default     = 420
  description = "Seconds the ASG waits before trusting ELB health — Windows boots are slow; too short and even good instances get culled."
}

variable "health_check_path" {
  type    = string
  default = "/health"
}

variable "service_port" {
  type    = number
  default = 80
}

variable "attach_extra_instance_policy" {
  type        = bool
  default     = false
  description = "Whether to attach extra_instance_policy_json to the instance role. Separate static flag because the JSON itself is often known only after apply, which count can't depend on."
}

variable "extra_instance_policy_json" {
  type        = string
  default     = null
  description = "Optional extra IAM policy JSON attached to the instance role (e.g. read access to the scenario's secret)."
}
