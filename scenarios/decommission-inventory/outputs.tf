output "region" {
  value = var.region
}

output "vpc_id" {
  value = aws_vpc.this.id
}

# The out-of-band orphans (seeded by up.sh, never Terraform-managed) land in
# the same subnet and security group as production — a real account rarely
# gives a manual launch its own networking.
output "orphan_subnet_id" {
  value = aws_subnet.public[0].id
}

output "orphan_security_group_id" {
  value = aws_security_group.instances.id
}

output "production_instance_id" {
  value = aws_instance.production.id
}
