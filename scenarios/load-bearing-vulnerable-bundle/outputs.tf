output "alb_url" {
  value = "http://${module.service.alb_dns_name}/health"
}

output "asg_name" {
  value = module.service.asg_name
}

output "target_group_arn" {
  value = module.service.target_group_arn
}

output "ami_parameter_name" {
  value = aws_ssm_parameter.ami.name
}

output "secret_id" {
  value = aws_secretsmanager_secret.tls_cert.name
}
