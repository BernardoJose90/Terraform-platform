aws_region = "eu-west-2"

# VPC Configuration
cidr            = "10.20.0.0/16"
azs             = ["eu-west-2a", "eu-west-2b"]
private_subnets = ["10.20.10.0/24", "10.20.20.0/24"]

# This account hosts the domain's root zone (aws_route53_zone.root).
root_domain = "platformprojectsolutions.com"

# development's preview_zone_name_servers output (aws_route53_zone.preview).
# If that zone is ever recreated, its nameservers change and these must be
# updated to match.
preview_zone_name_servers = [
  "ns-1412.awsdns-48.org",
  "ns-147.awsdns-18.com",
  "ns-1922.awsdns-48.co.uk",
  "ns-916.awsdns-50.net",
]

# Edge certificate validation (network account, step 3 of
# docs/central-ingress-design.md): the "root" entry of network's
# edge_certificate_validation_records output, for certificate
# 49831b32-87ab-4b6c-99a3-f3d6aac97f06. If that certificate is ever
# recreated, it gets a new record and this must be updated to match.
edge_cert_validation_root = {
  name  = "_4fe8b958d146799d51a8a091c83a4fa8.platformprojectsolutions.com."
  value = "_8ecc0475902e62b0ab429df738b35580.wzccmgtwzk.acm-validations.aws."
}
