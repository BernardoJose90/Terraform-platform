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
# docs/central-ingress-design.md). After network's step-2 apply, run
#   terraform -chdir=member-accounts/network output edge_certificate_validation_records
# (or read it in the apply log) and paste the "root" entry here,
# uncommented, within 72 hours. Leave commented to skip the record.
# edge_cert_validation_root = {
#   name  = "_xxxxxxxx.platformprojectsolutions.com."
#   value = "_yyyyyyyy.zzzzzzzz.acm-validations.aws."
# }
