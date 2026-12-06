output "public_ip" {
  description = "Elastic IP of the node. All app traffic arrives here."
  value       = aws_eip.node.public_ip
}

output "name_servers" {
  description = "Set these as the NS records for `domain` at your registrar or parent zone."
  value       = aws_route53_zone.this.name_servers
}

output "autoscaling_group_name" {
  description = "ASG that owns the node. scripts/*.sh use it to find the current instance."
  value       = aws_autoscaling_group.node.name
}

output "data_volume_id" {
  description = "Persistent EBS volume holding cluster state."
  value       = aws_ebs_volume.data.id
}

output "kubeconfig_ssm_parameter" {
  description = "SSM parameter where the node publishes its admin kubeconfig."
  value       = local.ssm_param_kubeconfig
}

output "sops_age_key_ssm_parameter" {
  description = "SSM parameter the node reads the SOPS age private key from (written by scripts/sops-init.sh)."
  value       = local.ssm_param_sops_age_key
}

output "ami_id" {
  description = "AMI the node currently launches from."
  value       = local.ami_id
}
