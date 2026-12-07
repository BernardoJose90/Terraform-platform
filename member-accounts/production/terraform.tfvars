aws_region = "eu-west-2"

# VPC Configuration
cidr            = "10.20.0.0/16"
azs             = ["eu-west-2a", "eu-west-2b"]
private_subnets = ["10.20.10.0/24", "10.20.20.0/24"]

# This account hosts the domain's root zone (aws_route53_zone.root).
root_domain = "platformprojectsolutions.com"

# development's preview_zone_name_servers output, after development has
# been applied. Leave empty until then.
preview_zone_name_servers = []
