###############################################################################
# Central ingress — the edge (docs/central-ingress-design.md).
#
# Step 2: the HTTPS certificate the edge ALB will use. Everything else
# (ALB, listeners, target groups, WAF) arrives in step 4, gated on
# networking_enabled.
###############################################################################

# One certificate for every hostname the edge ALB serves:
#   <root_domain>            the bare domain            (production)
#   *.<root_domain>          app1.<root_domain>, …      (production)
#   *.preview.<root_domain>  <app>-pr-<n>.preview.…     (development)
# A wildcard covers exactly one label, so *.<root_domain> does not cover
# the preview names; they need their own entry.
#
# DNS validation needs a CNAME in the zone that owns each name, and those
# zones are in production (root) and development (preview), not here. The
# records are printed by output "edge_certificate_validation_records" and
# copied by hand into those accounts' tfvars (design doc D4). ACM keeps
# retrying for 72 hours from creation: if they aren't in place by then,
# `terraform apply -replace=aws_acm_certificate.edge` and copy the new ones.
#
# Not gated on networking_enabled: it's free, and recreating it would mean
# new validation records to copy. Teardown excludes it for the same reason.
resource "aws_acm_certificate" "edge" {
  # checkov:skip=CKV2_AWS_71:Wildcard on purpose — every app and every per-PR preview gets its own hostname under these two names.
  domain_name               = var.root_domain
  subject_alternative_names = ["*.${var.root_domain}", "*.preview.${var.root_domain}"]
  validation_method         = "DNS"
  tags                      = var.tags

  lifecycle {
    create_before_destroy = true
  }
}

locals {
  # <root_domain> and *.<root_domain> always share one validation record,
  # so distinct() leaves exactly one per zone.
  edge_cert_validation = {
    root = one(distinct([
      for o in aws_acm_certificate.edge.domain_validation_options : {
        name  = o.resource_record_name
        value = o.resource_record_value
      } if !endswith(o.domain_name, ".preview.${var.root_domain}")
    ]))
    preview = one(distinct([
      for o in aws_acm_certificate.edge.domain_validation_options : {
        name  = o.resource_record_name
        value = o.resource_record_value
      } if endswith(o.domain_name, ".preview.${var.root_domain}")
    ]))
  }
}
