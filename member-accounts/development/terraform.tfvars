aws_region = "eu-west-2"

# VPC Configuration
cidr            = "10.30.0.0/16"
azs             = ["eu-west-2a", "eu-west-2b", "eu-west-2c"]
private_subnets = ["10.30.10.0/24", "10.30.20.0/24", "10.30.30.0/24"]

# Development runs as a standalone, isolated VPC for now — detached from the
# Transit Gateway. No egress, no cross-account routing, no dependency on the
# network account. Set true (with the network account applied) to reattach..
tgw_attachment_enabled = true

eks_endpoint_public_access_cidrs = ["187.40.35.213/32"]
eks_enabled                      = false

# Root zone is in the production account. This account hosts
# preview.<root_domain> (aws_route53_zone.preview in main.tf).
root_domain = "platformprojectsolutions.com"

# Edge certificate validation (network account, step 3 of
# docs/central-ingress-design.md). After network's step-2 apply, run
#   terraform -chdir=member-accounts/network output edge_certificate_validation_records
# (or read it in the apply log) and paste the "preview" entry here,
# uncommented, within 72 hours. Leave commented to skip the record.
# edge_cert_validation_preview = {
#   name  = "_xxxxxxxx.preview.platformprojectsolutions.com."
#   value = "_yyyyyyyy.zzzzzzzz.acm-validations.aws."
# }
