variable "aws_region" {
  description = "AWS region to deploy the production environment into."
  type        = string
  default     = "eu-west-2"

}

variable "cidr" {
  description = "CIDR block (an IP address range) for the production Virtual Private Cloud (VPC)."
  type        = string
  default     = "10.20.0.0/16"
}

variable "azs" {
  description = "Availability Zones (AZs) to deploy the production VPC and Transit Gateway (TGW) attachment into."
  type        = list(string)
  default     = ["eu-west-2a", "eu-west-2b"]
}

variable "private_subnets" {
  description = "Transit Gateway (TGW) attachment subnets, one per Availability Zone (AZ)."
  type        = list(string)
  default     = ["10.20.10.0/24", "10.20.20.0/24", "10.20.110.0/24"]
}

variable "tags" {
  description = "Tags applied to all resources in this account"
  type        = map(string)
  default = {
    ManagedBy   = "Terraform"
    Environment = "production"
    Service     = "production"
  }
}

variable "networking_enabled" {
  description = <<-EOT
    Master switch for the billable networking layer in this account.
    Setting this to false stops the spend; the account, its OpenID
    Connect (OIDC) roles, its state file, and its Systems Manager (SSM)
    entries all survive. This is a pause, not a teardown.

    ORDERING: production and development must both be applied with this
    set to false BEFORE the network account is flipped. The Transit
    Gateway (TGW) cannot be deleted while spoke attachments still exist.
  EOT
  type        = bool
  default     = true
}

variable "root_domain" {
  description = "The platform's root domain, e.g. platformprojectsolutions.com. aws_route53_zone.root in this account is its authoritative zone."
  type        = string
}

variable "preview_zone_name_servers" {
  description = "The 4 nameservers of development's preview.<root_domain> zone (development's preview_zone_name_servers output). Empty skips the delegation record, for the first apply before development's zone exists."
  type        = list(string)
  default     = []

  validation {
    condition     = length(var.preview_zone_name_servers) == 0 || length(var.preview_zone_name_servers) == 4
    error_message = "A Route53 hosted zone has exactly 4 nameservers. Copy all 4 from development's preview_zone_name_servers output."
  }
}

variable "edge_cert_validation_root" {
  description = "The edge certificate's validation record for <root_domain> and *.<root_domain> (it goes in this account's root zone): network's edge_certificate_validation_records output, the \"root\" entry. null (the default) skips the record."
  type = object({
    name  = string
    value = string
  })
  default = null

  validation {
    condition     = var.edge_cert_validation_root == null || (startswith(var.edge_cert_validation_root.name, "_") && endswith(trimsuffix(var.edge_cert_validation_root.value, "."), ".acm-validations.aws"))
    error_message = "Copy name and value exactly from network's edge_certificate_validation_records output: the name starts with \"_\" and the value ends in acm-validations.aws."
  }
}
