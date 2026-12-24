output "cluster_name" {
  description = "EKS cluster name."
  value       = aws_eks_cluster.this.name
}

output "region" {
  description = "AWS region of the platform."
  value       = var.region
}

output "availability_zones" {
  description = "Zones in use. Copy them into `availability_zones` to pin them."
  value       = local.availability_zones
}

output "load_balancer_dns_name" {
  description = "Address of the ingress load balancer. All app traffic arrives here."
  value       = aws_lb.ingress.dns_name
}

output "name_servers" {
  description = "Set these as the NS records for `domain` at your registrar or parent zone."
  value       = aws_route53_zone.this.name_servers
}

# Values Flux substitutes into manifests as $${VAR}. scripts/bootstrap-flux.sh
# writes them to the flux-system/cluster-vars ConfigMap.
output "cluster_vars" {
  description = "Contents of the flux-system/cluster-vars ConfigMap."
  value = {
    CLUSTER_NAME = var.name
    DOMAIN       = var.domain
    ACME_EMAIL   = var.acme_email
    AWS_REGION   = var.region
    VPC_CIDR     = var.vpc_cidr
  }
}
