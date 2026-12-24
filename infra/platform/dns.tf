# Route53 hosted zone for the platform domain. After the first apply, set your
# registrar's (or parent zone's) NS records to the `name_servers` output.
#
# Apex and wildcard records point at the load balancer, so any <app>.<domain>
# host works without per-app DNS changes. cert-manager then issues a
# certificate per Ingress host with the HTTP-01 challenge.

resource "aws_route53_zone" "this" {
  name    = var.domain
  comment = "${var.name} platform (managed by OpenTofu)"
}

resource "aws_route53_record" "ingress" {
  for_each = toset([var.domain, "*.${var.domain}"])

  zone_id = aws_route53_zone.this.zone_id
  name    = each.value
  type    = "A"

  alias {
    name                   = aws_lb.ingress.dns_name
    zone_id                = aws_lb.ingress.zone_id
    evaluate_target_health = false
  }
}
