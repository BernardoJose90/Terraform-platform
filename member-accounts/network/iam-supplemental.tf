###############################################################################
# Extra permissions for this account's TerraformDeploy role: the central
# ingress (docs/central-ingress-design.md) — the internet-facing edge ALB,
# its listeners, rules and target groups, the WAF web ACL in front of it,
# and the /edge/* SSM parameters the spokes read.
#
# Why here and not in modules/github-oidc-roles: no other account runs an
# internet-facing load balancer in this design, and IAM caps ALL of a
# role's inline policies at 10,240 characters COMBINED. The shared policy
# is ~8,000 of that in every account, and security already adds its own
# SSOIdentityCenterAccess (iam-supplemental.tf there) on top. Adding these
# statements to the shared policy pushed security over the limit (#430).
# Same pattern as security's file: account-specific extras live in the
# account.
#
# network's boundary (extra_policy_json in main.tf) already allows all of
# this; this policy is the exact action list inside that ceiling.
###############################################################################

resource "aws_iam_role_policy" "terraform_deploy_edge_ingress" {
  name = "EdgeIngressAccess"
  role = module.github-oidc-roles.role_name

  # The combined limit again: the shared TerraformDeployPermissions policy
  # shrinks in the same apply that adds this one. Adding this first would
  # put the role over 10,240 characters for a moment and fail the apply.
  depends_on = [module.github-oidc-roles]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Reads are wildcards for the same reason as ReadDns in the shared
        # policy (provider refresh calls change between versions). "*"
        # because elasticloadbalancing:Describe* and wafv2:List* have no
        # resource-level scoping.
        Sid    = "ReadLoadBalancingAndWaf"
        Effect = "Allow"
        Action = [
          "elasticloadbalancing:Describe*",
          "wafv2:Get*",
          "wafv2:List*",
          "wafv2:Describe*",
          "wafv2:CheckCapacity",
        ]
        Resource = "*"
      },
      {
        # Load balancers, listeners, rules and target groups all live under
        # this account's eu-west-2 elasticloadbalancing ARNs, creation
        # included. Verb wildcards rather than the ~23 exact actions, to
        # keep the role's combined inline policies well under 10,240
        # characters; the Resource still pins them to this account's own
        # load balancers. Deliberately no Register*/Deregister*: targets are
        # registered by each spoke's Load Balancer Controller through its
        # own cross-account role, never by Terraform. Set* includes
        # SetWebAcl, which wafv2:AssociateWebACL needs on the ALB.
        Sid    = "ManageLoadBalancing"
        Effect = "Allow"
        Action = [
          "elasticloadbalancing:Create*",
          "elasticloadbalancing:Delete*",
          "elasticloadbalancing:Modify*",
          "elasticloadbalancing:Set*",
          "elasticloadbalancing:Add*",
          "elasticloadbalancing:Remove*",
        ]
        Resource = "arn:aws:elasticloadbalancing:eu-west-2:${local.network_account_id}:*"
      },
      {
        # A web ACL that uses AWS managed rule groups is also authorised
        # against those rule groups, which live under AWS's own ARNs rather
        # than this account's, so this is scoped to the region instead.
        Sid    = "ManageWaf"
        Effect = "Allow"
        Action = [
          "wafv2:CreateWebACL",
          "wafv2:UpdateWebACL",
          "wafv2:DeleteWebACL",
          "wafv2:AssociateWebACL",
          "wafv2:DisassociateWebACL",
          "wafv2:TagResource",
          "wafv2:UntagResource",
        ]
        Resource = "arn:aws:wafv2:eu-west-2:*"
      },
      {
        # AWSServiceRoleForElasticLoadBalancing, created by AWS the first
        # time a load balancer is launched in the account.
        Sid      = "ElbServiceLinkedRole"
        Effect   = "Allow"
        Action   = "iam:CreateServiceLinkedRole"
        Resource = "*"
        Condition = {
          StringEquals = { "iam:AWSServiceName" = "elasticloadbalancing.amazonaws.com" }
        }
      },
      {
        # The edge ALB's DNS name and zone ID, published for the spokes to
        # read (same one-way handoff as /transit-gateway/*).
        Sid    = "EdgeSsmParameters"
        Effect = "Allow"
        Action = [
          "ssm:GetParameter",
          "ssm:GetParameters",
          "ssm:PutParameter",
          "ssm:DeleteParameter",
          "ssm:AddTagsToResource",
          "ssm:RemoveTagsFromResource",
          "ssm:ListTagsForResource",
        ]
        Resource = "arn:aws:ssm:eu-west-2:${local.network_account_id}:parameter/edge/*"
      },
    ]
  })
}
