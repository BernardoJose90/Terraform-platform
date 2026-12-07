output "tgw_attachment_id" {
  description = "Transit Gateway (TGW) VPC attachment ID for the production spoke. Null when networking_enabled = false."
  value       = one(module.tgw_attachment[*].attachment_id)
}

output "vpc_id" {
  description = "Null when networking_enabled = false."
  value       = one(module.vpc[*].vpc_id)
}

output "vpc_cidr" {
  description = "Null when networking_enabled = false."
  value       = one(module.vpc[*].vpc_cidr)
}

output "root_zone_name_servers" {
  description = "The root zone's 4 nameservers. Set the domain registration's nameservers to these (Route53 > Registered domains > Edit name servers) so the domain resolves through this zone."
  value       = aws_route53_zone.root.name_servers
}
