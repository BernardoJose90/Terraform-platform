# Drift report: network

Generated 2026-12-01 18:40 UTC by run https://github.com/BernardoJose90/Terraform-platform/actions/runs/46717290262

**Drifted resources (5):**

```
module.egress_vpc[0].module.vpc.aws_nat_gateway.this[0]
module.egress_vpc[0].module.vpc.aws_nat_gateway.this[1]
module.egress_vpc[0].module.vpc.aws_route_table.private[0]
module.egress_vpc[0].module.vpc.aws_route_table.private[1]
module.egress_vpc[0].module.vpc.aws_route_table.public[0]
```

Resource addresses only, no attribute values. For the full plan output, download the `drift-report-network` artifact from run https://github.com/BernardoJose90/Terraform-platform/actions/runs/46717290262 (kept 30 days).
