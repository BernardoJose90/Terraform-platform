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
# docs/central-ingress-design.md): the "preview" entry of network's
# edge_certificate_validation_records output, for certificate
# 49831b32-87ab-4b6c-99a3-f3d6aac97f06. If that certificate is ever
# recreated, it gets a new record and this must be updated to match.
edge_cert_validation_preview = {
  name  = "_3b9b0a2d1f800418bec74e01988a5bac.preview.platformprojectsolutions.com."
  value = "_b83ed1f4a553b32105f8d9521deb0bb6.wzccmgtwzk.acm-validations.aws."
}
