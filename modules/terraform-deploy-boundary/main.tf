# ===============================================================================================================================================================================================================
# The shared permissions policy in github-oidc-roles is wide on purpose: it's written to cover whatever any account
# might need. That means an account like monitoring, which has no infrastructure at all yet, still technically holds
# ec2:* (full EC2 access), IAM (Identity and Access Management) role creation, RAM (Resource Access Manager) sharing,
# and so on — purely because it uses the same module as network, which genuinely needs all of that.
#
# This module doesn't touch that shared policy (github_actions_trust_policy). Instead, it creates a second, separate
# IAM policy — a "permissions boundary" — attached to the same TerraformDeploy role. A permissions boundary is a cap:
# AWS enforces both policies (the shared one and this boundary) at once, and only allows what BOTH of them permit.
# So even though the shared policy still grants ec2:* to every account, an account whose boundary doesn't set
# enable_vpc_networking = true can never actually use those network-related IAM permissions.
#
# In short: this file answers "of everything that role could possibly do, what should THIS specific account actually
# be allowed to use?"
#
# ===============================================================================================================================================================================================================

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "terraform_deploy_boundary" {
  # Read-only on this boundary policy's own resource, so `terraform plan`/
  # `apply` can refresh it on every future run without needing any write
  # access to it. The ARN (Amazon Resource Name) is hardcoded here (not a
  # reference to the resource below) because referencing
  # aws_iam_policy.terraform_deploy_boundary.arn from inside its own policy
  # document would create a circular dependency. IAM policy ARNs can be
  # predicted from the account ID plus the policy name, so hardcoding it
  # here is safe.
  #
  # Deliberately no write access to this policy (its content or its
  # attachment) — if TerraformDeploy could edit or detach its own boundary,
  # the boundary wouldn't be a real ceiling on what it can do. Changing it
  # requires scripts/apply-boundary.sh (SSO AdministratorAccess, which this
  # boundary doesn't cap), run before merging. The management account
  # break-glass path does NOT work here: it still assumes TerraformDeploy,
  # which this boundary caps however it's assumed (see that script's
  # header).
  statement {
    sid    = "ReadOwnBoundaryPolicy"
    effect = "Allow"
    actions = [
      "iam:GetPolicy",
      "iam:GetPolicyVersion",
      "iam:ListPolicyVersions",
    ]
    resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/TerraformDeployPermissionsBoundary"]
  }

  # TerraformDeploy and TerraformPlan themselves — modules/github-oidc-roles
  # creates and manages both roles in every account, including their inline
  # role policies and (for TerraformPlan) its two policy attachments. This
  # is scoped to exactly these two role ARNs: TerraformDeploy can manage its
  # own and TerraformPlan's role definitions, but can't create or modify any
  # role outside this pair. That closes off a privilege-escalation path
  # where a role could otherwise grant itself broader access by creating or
  # editing other IAM roles — the same gap terraform-org's boundary closes
  # for its own fixed role list.
  statement {
    sid    = "ManageOwnDeployAndPlanRoles"
    effect = "Allow"
    actions = [
      "iam:GetRole",
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:PutRolePolicy",
      "iam:GetRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
      "iam:UpdateRole",
      "iam:UpdateAssumeRolePolicy",
    ]
    resources = [
      "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.role_name}",
      "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.plan_role_name}",
    ]
  }

  # TerraformPlanS3Policy — the one standalone, self-managed IAM policy
  # that modules/github-oidc-roles creates in every account (attached to
  # TerraformPlan for state-locking write access). Its name is fixed by
  # that module, so — unlike a VPC's dynamically-named flow-log role — this
  # can be scoped to an exact ARN.
  statement {
    sid    = "ManageOwnPlanS3Policy"
    effect = "Allow"
    actions = [
      "iam:CreatePolicy",
      "iam:GetPolicy",
      "iam:GetPolicyVersion",
      "iam:ListPolicyVersions",
      "iam:CreatePolicyVersion",
      "iam:DeletePolicyVersion",
      "iam:DeletePolicy",
      "iam:TagPolicy",
      "iam:UntagPolicy",
      "iam:ListPolicyTags",
    ]
    resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/TerraformPlanS3Policy"]
  }

  # This account's own GitHub OIDC (OpenID Connect) provider — one per
  # account, one exact URL, so (unlike the roles above) this can be scoped
  # to a single exact ARN rather than left wide.
  statement {
    sid    = "ManageOwnOidcProvider"
    effect = "Allow"
    actions = [
      "iam:GetOpenIDConnectProvider",
      "iam:ListOpenIDConnectProviders",
      "iam:CreateOpenIDConnectProvider",
      "iam:DeleteOpenIDConnectProvider",
      # Tag/Untag because the upstream module sets tags on this resource -
      # same "tag on create (or tag change) needs its own permission"
      # pattern as the EksOidcProvider statement below.
      "iam:TagOpenIDConnectProvider",
      "iam:UntagOpenIDConnectProvider",
      "iam:ListOpenIDConnectProviderTags",
    ]
    resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/token.actions.githubusercontent.com"]
  }

  # Matches modules/github-oidc-roles' own SSMParameterStore scope exactly:
  # the management account's /organizations/* and /transit-gateway/* SSM
  # (Systems Manager) parameter paths, plus this account's own copies of
  # the same two trees, plus this account's own /apps/* tree (app runtime
  # config, e.g. a database hostname, that External Secrets Operator
  # syncs into the cluster — never in the management account).
  statement {
    sid    = "SSMOrganizationsAndTgwParameters"
    effect = "Allow"
    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:GetParametersByPath",
      "ssm:PutParameter",
      "ssm:DeleteParameter",
      "ssm:AddTagsToResource",
      "ssm:RemoveTagsFromResource",
      "ssm:ListTagsForResource",
    ]
    resources = [
      "arn:aws:ssm:eu-west-2:${var.management_account_id}:parameter/organizations/*",
      "arn:aws:ssm:eu-west-2:${var.management_account_id}:parameter/transit-gateway/*",
      "arn:aws:ssm:eu-west-2:${data.aws_caller_identity.current.account_id}:parameter/organizations/*",
      "arn:aws:ssm:eu-west-2:${data.aws_caller_identity.current.account_id}:parameter/transit-gateway/*",
      "arn:aws:ssm:eu-west-2:${data.aws_caller_identity.current.account_id}:parameter/apps/*",
    ]
  }

  # Same as modules/github-oidc-roles' SSMDescribeParameters — this action
  # is a whole-account search/filter, AWS never lets it be scoped to
  # specific parameters, so it has to stay wide even in a boundary meant to
  # narrow things down.
  statement {
    sid       = "SSMDescribeParameters"
    effect    = "Allow"
    actions   = ["ssm:DescribeParameters"]
    resources = ["*"]
  }

  statement {
    sid       = "AssumeManagementSSMReadOnly"
    effect    = "Allow"
    actions   = ["sts:AssumeRole"]
    resources = ["arn:aws:iam::${var.management_account_id}:role/SSMReadOnly"]
  }

  # Only present for an account that actually passes
  # extra_assumable_role_arns to its own github-oidc-roles call (e.g. a
  # spoke assuming its Transit Gateway wiring role in the network account)
  # — see that variable's description for why this has to match exactly.
  dynamic "statement" {
    for_each = length(var.extra_assumable_role_arns) > 0 ? [1] : []
    content {
      sid       = "AssumeExtraRoles"
      effect    = "Allow"
      actions   = ["sts:AssumeRole"]
      resources = var.extra_assumable_role_arns
    }
  }

  # This account's own Terraform state file in S3 — locked to just its own
  # folder, matching modules/github-oidc-roles' own StateFileAccess scope.
  statement {
    sid    = "StateFileAccess"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
    ]
    resources = [
      "arn:aws:s3:::${var.state_bucket_name}/${var.state_key_prefix}/*"
    ]
  }

  statement {
    sid       = "ListOwnPrefixOnly"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${var.state_bucket_name}"]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${var.state_key_prefix}/*"]
    }
  }

  # modules/vpc's VPC (Virtual Private Cloud) / subnet / route-table /
  # Transit Gateway attachment resources — same scope as
  # modules/github-oidc-roles' own NetworkAndCompute statement. Can't be
  # narrowed further than "the whole service": these actions apply to
  # resources that don't exist yet at plan time.
  dynamic "statement" {
    for_each = var.enable_vpc_networking ? [1] : []
    content {
      sid       = "NetworkAndCompute"
      effect    = "Allow"
      actions   = ["ec2:*"]
      resources = ["*"]
    }
  }

  # The upstream terraform-aws-modules/vpc module (which modules/vpc
  # builds on) creates a flow-log delivery role with a Terraform-generated
  # name whenever enable_flow_log is set (that module's own default) —
  # unlike the named roles below, there's no fixed ID to scope this to
  # before the role exists, the same reasoning as modules/github-oidc-roles'
  # own ManageInstanceRoles statement.
  dynamic "statement" {
    for_each = var.enable_vpc_networking ? [1] : []
    content {
      sid    = "ManageFlowLogDeliveryRole"
      effect = "Allow"
      actions = [
        "iam:CreateRole",
        "iam:GetRole",
        "iam:DeleteRole",
        "iam:TagRole",
        "iam:UntagRole",
        "iam:AttachRolePolicy",
        "iam:DetachRolePolicy",
        "iam:PutRolePolicy",
        "iam:GetRolePolicy",
        "iam:DeleteRolePolicy",
        "iam:ListRolePolicies",
        "iam:ListAttachedRolePolicies",
        "iam:ListInstanceProfilesForRole",
        "iam:UpdateRole",
        "iam:UpdateAssumeRolePolicy",
      ]
      resources = ["*"]
    }
  }

  dynamic "statement" {
    for_each = var.enable_vpc_networking ? [1] : []
    content {
      sid       = "PassFlowLogDeliveryRole"
      effect    = "Allow"
      actions   = ["iam:PassRole"]
      resources = ["*"]
      condition {
        test     = "StringEquals"
        variable = "iam:PassedToService"
        values   = ["vpc-flow-logs.amazonaws.com"]
      }
    }
  }

  dynamic "statement" {
    for_each = var.enable_vpc_networking ? [1] : []
    content {
      sid    = "ManageFlowLogCloudWatchPolicy"
      effect = "Allow"
      actions = [
        "iam:CreatePolicy",
        "iam:GetPolicy",
        "iam:DeletePolicy",
        "iam:CreatePolicyVersion",
        "iam:DeletePolicyVersion",
        "iam:ListPolicyVersions",
        "iam:GetPolicyVersion",
        "iam:TagPolicy",
        "iam:UntagPolicy",
        "iam:ListPolicyTags",
      ]
      resources = ["*"]
    }
  }


  # modules/vpc's flow-log encryption key (KMS = Key Management Service) —
  # this only lets Terraform manage the key. It never lets the key be used
  # to encrypt or decrypt data, and never hands out access to it (no
  # kms:CreateGrant).
  dynamic "statement" {
    for_each = var.enable_vpc_networking ? [1] : []
    content {
      sid    = "FlowLogKmsKey"
      effect = "Allow"
      actions = [
        "kms:CreateKey",
        "kms:DescribeKey",
        "kms:GetKeyPolicy",
        "kms:PutKeyPolicy",
        "kms:GetKeyRotationStatus",
        "kms:EnableKeyRotation",
        "kms:DisableKeyRotation",
        "kms:EnableKey",
        "kms:DisableKey",
        "kms:UpdateKeyDescription",
        "kms:ScheduleKeyDeletion",
        "kms:CancelKeyDeletion",
        "kms:TagResource",
        "kms:UntagResource",
        "kms:ListResourceTags",
        "kms:CreateAlias",
        "kms:DeleteAlias",
        "kms:UpdateAlias",
        "kms:ListAliases",
      ]
      resources = ["*"]
    }
  }

  # Ceiling for modules/github-oidc-roles' CloudWatchLogGroups statement,
  # which holds the exact action list. logs:* here rather than mirroring
  # it, to stay under IAM's 6,144-character managed policy limit (see
  # ManageAppS3Buckets below).
  dynamic "statement" {
    for_each = var.enable_vpc_networking ? [1] : []
    content {
      sid       = "FlowLogCloudWatchLogGroup"
      effect    = "Allow"
      actions   = ["logs:*"]
      resources = ["*"]
    }
  }

  # modules/eks's cluster, node groups, add-ons, access entries, and Pod
  # Identity associations — same eks:* wildcard reasoning as
  # NetworkAndCompute's ec2:* above.
  dynamic "statement" {
    for_each = var.enable_eks ? [1] : []
    content {
      sid       = "EksManagement"
      effect    = "Allow"
      actions   = ["eks:*"]
      resources = ["*"]
    }
  }

  # Ceiling for modules/github-oidc-roles' KarpenterInterruptionQueue
  # statement, which holds the exact SQS/EventBridge action list. sqs:* and
  # events:* here rather than mirroring that list, to stay under IAM's
  # 6,144-character managed policy limit (see ManageAppS3Buckets below).
  # Gated by the same enable_eks flag rather than a separate one — nothing
  # in this repo turns on Karpenter without also running EKS, so a
  # dedicated enable_karpenter boundary flag would just be a second switch
  # that always moves in lockstep with this one.
  dynamic "statement" {
    for_each = var.enable_eks ? [1] : []
    content {
      sid       = "KarpenterInterruptionQueue"
      effect    = "Allow"
      actions   = ["sqs:*", "events:*"]
      resources = ["*"]
    }
  }

  # Handing the cluster role, node role, and Pod Identity role to the EKS
  # service — a separate permission from being able to create those roles
  # (see ManageFlowLogDeliveryRole above for why AWS treats these as two
  # different grants).
  dynamic "statement" {
    for_each = var.enable_eks ? [1] : []
    content {
      sid       = "PassEksRoles"
      effect    = "Allow"
      actions   = ["iam:PassRole"]
      resources = ["*"]
      condition {
        test     = "StringEquals"
        variable = "iam:PassedToService"
        values   = ["eks.amazonaws.com", "pods.eks.amazonaws.com"]
      }
    }
  }

  # CreateAccessEntry for an EC2_LINUX entry (Karpenter's node role, via the
  # community karpenter submodule's aws_eks_access_entry.node) also checks
  # iam:PassRole on that role, but doesn't satisfy PassEksRoles' iam:PassedToService
  # condition above — so it gets its own unconditioned grant, scoped by name
  # to this account's Karpenter-* roles instead.
  dynamic "statement" {
    for_each = var.enable_eks ? [1] : []
    content {
      sid       = "PassKarpenterNodeRoleForAccessEntry"
      effect    = "Allow"
      actions   = ["iam:PassRole"]
      resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/Karpenter-*"]
    }
  }

  # EKS provisions its own AWS-managed service-linked roles the first time
  # they're needed — AWSServiceRoleForAmazonEKS (cluster creation) and
  # AWSServiceRoleForAmazonEKSNodegroup (managed node group creation).
  # Scoped by AWSServiceName so this can't be used to create a
  # service-linked role for any other AWS service. Deliberately does NOT
  # include pods.eks.amazonaws.com: AWS's own EKS Pod Identity docs list
  # iam:PassRole (above) as the only caller-side prerequisite — there is
  # no documented AWSServiceRoleForAmazonEKSPodIdentity service-linked
  # role, so granting it here would be an unjustified, unused permission.
  #
  # spot.amazonaws.com: AWSServiceRoleForEC2Spot, needed before Karpenter
  # can launch Spot nodes. Mirrors the same entry in modules/github-oidc-roles.
  # This boundary change needs the break-glass apply (see this file's header):
  # TerraformDeploy can't edit its own boundary.
  #
  # rds.amazonaws.com: AWSServiceRoleForRDS, created the first time an RDS
  # instance is launched in the account. Appended here (under enable_rds)
  # rather than as its own statement to save characters against the
  # 6,144-character limit (see ManageAppS3Buckets below).
  dynamic "statement" {
    for_each = var.enable_eks || var.enable_rds ? [1] : []
    content {
      sid       = "EksServiceLinkedRoles"
      effect    = "Allow"
      actions   = ["iam:CreateServiceLinkedRole"]
      resources = ["*"]
      condition {
        test     = "StringEquals"
        variable = "iam:AWSServiceName"
        values = concat(
          var.enable_eks ? ["eks.amazonaws.com", "eks-nodegroup.amazonaws.com", "spot.amazonaws.com"] : [],
          var.enable_rds ? ["rds.amazonaws.com"] : [],
        )
      }
    }
  }

  # EKS's CreateCluster call needs to grant itself use of the caller-owned
  # KMS key behind encryption_config (Kubernetes Secrets envelope
  # encryption) — that's a KMS grant, a separate mechanism from the key
  # policy already set on that key. AWS's own docs are explicit that
  # kms:GrantIsForAWSResource cannot be used to scope this for
  # CreateCluster, so this has to stay unscoped by resource, the same as
  # the other dynamically-named-key KMS statements above.
  dynamic "statement" {
    for_each = var.enable_eks ? [1] : []
    content {
      sid    = "EksKmsGrant"
      effect = "Allow"
      actions = [
        "kms:CreateGrant",
        "kms:ListGrants",
        "kms:RevokeGrant",
      ]
      resources = ["*"]
    }
  }

  # modules/eks exposes oidc_provider_arn for a workload that needs IRSA
  # instead of Pod Identity (e.g. an add-on that doesn't yet support Pod
  # Identity), so the upstream module's IRSA OIDC provider stays on. This
  # is a SEPARATE provider from ManageOwnOidcProvider's GitHub Actions one
  # above — it's per-cluster, dynamically named
  # (oidc.eks.<region>.amazonaws.com/id/<cluster-specific-id>), so it
  # can't be scoped to a fixed ARN the way the GitHub one can. Includes
  # TagOpenIDConnectProvider because the upstream module sets tags at
  # creation — same "tag on create needs its own permission" pattern as
  # elsewhere in this file.
  dynamic "statement" {
    for_each = var.enable_eks ? [1] : []
    content {
      sid    = "EksOidcProvider"
      effect = "Allow"
      actions = [
        "iam:CreateOpenIDConnectProvider",
        "iam:GetOpenIDConnectProvider",
        "iam:DeleteOpenIDConnectProvider",
        "iam:TagOpenIDConnectProvider",
        "iam:UntagOpenIDConnectProvider",
        "iam:ListOpenIDConnectProviderTags",
      ]
      resources = ["*"]
    }
  }

  # member-accounts/development/main.tf looks up the SSO "administrators"
  # permission set's IAM role by name_regex (data.aws_iam_roles.sso_admin)
  # to grant it a cluster-admin access entry, since IAM Identity Center
  # generates that role's ARN with a suffix this repo doesn't control.
  # iam:ListRoles is a List-type action — AWS's own Service Authorization
  # Reference confirms it has no resource-level permissions at all, so
  # this can't be scoped narrower than "*".
  dynamic "statement" {
    for_each = var.enable_eks ? [1] : []
    content {
      sid       = "EksSsoRoleLookup"
      effect    = "Allow"
      actions   = ["iam:ListRoles"]
      resources = ["*"]
    }
  }

  # The upstream EKS module looks up the latest recommended AMI for a
  # managed node group via a public, AWS-owned SSM parameter (no account
  # ID in the ARN — this isn't one of our own parameters, and the other
  # SSM grant above is scoped to our own account/the management account's
  # /organizations and /transit-gateway paths, which don't cover this at
  # all). Scoped to this account's one region and the /aws/service/eks/
  # path specifically, not every AWS public parameter.
  dynamic "statement" {
    for_each = var.enable_eks ? [1] : []
    content {
      sid       = "EksOptimizedAmiLookup"
      effect    = "Allow"
      actions   = ["ssm:GetParameter"]
      resources = ["arn:aws:ssm:eu-west-2::parameter/aws/service/eks/*"]
    }
  }

  # modules/tgw's RAM (Resource Access Manager) resource share — only
  # network turns this on; no other account in this repo does resource
  # sharing.
  dynamic "statement" {
    for_each = var.enable_ram_sharing ? [1] : []
    content {
      sid    = "RAMPermissions"
      effect = "Allow"
      actions = [
        "ram:CreateResourceShare",
        "ram:DeleteResourceShare",
        "ram:AssociateResourceShare",
        "ram:DisassociateResourceShare",
        "ram:GetResourceShares",
        "ram:GetResourceShareAssociations",
        "ram:ListResourceSharePermissions",
        "ram:EnableSharingWithAwsOrganization",
        "ram:TagResource",
        "ram:UntagResource",
        "ram:ListTagsForResource",
      ]
      resources = ["*"]
    }
  }

  # SSO (Single Sign-On) / Identity Store admin — only security turns this
  # on. Mirrors security/iam-supplemental.tf's inline role policy exactly;
  # that file is what actually needs this granted (this just has to be at
  # least as wide, or its applies would start failing against this
  # boundary).
  dynamic "statement" {
    for_each = var.enable_sso_management ? [1] : []
    content {
      sid    = "SsoAdminPermissionSetsAndAssignments"
      effect = "Allow"
      actions = [
        "sso:ListInstances",
        "sso:CreatePermissionSet",
        "sso:DeletePermissionSet",
        "sso:DescribePermissionSet",
        "sso:UpdatePermissionSet",
        "sso:ListPermissionSets",
        "sso:TagResource",
        "sso:UntagResource",
        "sso:ListTagsForResource",
        "sso:AttachManagedPolicyToPermissionSet",
        "sso:DetachManagedPolicyFromPermissionSet",
        "sso:ListManagedPoliciesInPermissionSet",
        "sso:PutInlinePolicyToPermissionSet",
        "sso:GetInlinePolicyForPermissionSet",
        "sso:ProvisionPermissionSet",
        "sso:DescribeAccountAssignmentCreationStatus",
        "sso:DescribeAccountAssignmentDeletionStatus",
        "sso:DescribePermissionSetProvisioningStatus",
        "sso:CreateAccountAssignment",
        "sso:DeleteAccountAssignment",
        "sso:ListAccountAssignments",
      ]
      resources = ["*"]
    }
  }

  dynamic "statement" {
    for_each = var.enable_sso_management ? [1] : []
    content {
      sid    = "IdentityStoreGroupsUsersMemberships"
      effect = "Allow"
      actions = [
        "identitystore:CreateGroup",
        "identitystore:DeleteGroup",
        "identitystore:DescribeGroup",
        "identitystore:UpdateGroup",
        "identitystore:ListGroups",
        "identitystore:CreateUser",
        "identitystore:DeleteUser",
        "identitystore:DescribeUser",
        "identitystore:UpdateUser",
        "identitystore:ListUsers",
        "identitystore:CreateGroupMembership",
        "identitystore:DeleteGroupMembership",
        "identitystore:DescribeGroupMembership",
        "identitystore:GetGroupMembership",
        "identitystore:GetGroupMembershipId",
        "identitystore:ListGroupMemberships",
      ]
      resources = ["*"]
    }
  }

  # modules/ecr's KMS-encrypted repositories (repository_encryption_type
  # = "KMS", no explicit key, so this is always the AWS-managed aws/ecr
  # key). resources = ["*"] for the same reason as the flow-log key above
  # — an AWS-managed key's ID isn't known ahead of time to scope to.
  # DescribeKey/CreateGrant let a repository actually use the key;
  # RetireGrant is specifically what deleting a repository needs (see
  # modules/ecr's own header and AWS's ECR encryption-at-rest docs).
  dynamic "statement" {
    for_each = var.enable_ecr ? [1] : []
    content {
      sid    = "EcrKmsKey"
      effect = "Allow"
      actions = [
        "kms:DescribeKey",
        "kms:CreateGrant",
        "kms:RetireGrant",
      ]
      resources = ["*"]
    }
  }

  # modules/ecr itself — creating/managing the repository, its lifecycle
  # policy, and its (cross-account) repository policy. Scoped to every
  # repository in this account rather than a named list (unlike
  # ManageNamedRoles' fixed role names below) because an account with
  # enable_ecr = true is specifically a shared-registry account — every
  # repository in it is fair game, there's no "someone else's repo" to
  # protect it from here.
  dynamic "statement" {
    for_each = var.enable_ecr ? [1] : []
    content {
      sid    = "ManageEcrRepositories"
      effect = "Allow"
      actions = [
        "ecr:CreateRepository",
        "ecr:DeleteRepository",
        "ecr:DescribeRepositories",
        "ecr:TagResource",
        "ecr:UntagResource",
        "ecr:ListTagsForResource",
        "ecr:PutLifecyclePolicy",
        "ecr:GetLifecyclePolicy",
        "ecr:DeleteLifecyclePolicy",
        "ecr:SetRepositoryPolicy",
        "ecr:GetRepositoryPolicy",
        "ecr:DeleteRepositoryPolicy",
        "ecr:PutImageTagMutability",
        "ecr:PutImageScanningConfiguration",
      ]
      resources = ["arn:aws:ecr:eu-west-2:${data.aws_caller_identity.current.account_id}:repository/*"]
    }
  }

  # Ceiling for modules/github-oidc-roles' ManageAppS3Buckets and
  # EmptyAppS3BucketsOnDestroy statements, which hold the exact action
  # list. s3:* rather than mirroring that list because this boundary is a
  # managed policy, capped by IAM at 6,144 characters, and it was already
  # within ~50 characters of that before S3 was added. Still scoped to the
  # same *-<account_name> buckets, so the state bucket stays out of reach.
  dynamic "statement" {
    for_each = var.enable_s3 ? [1] : []
    content {
      sid     = "ManageAppS3Buckets"
      effect  = "Allow"
      actions = ["s3:*"]
      resources = [
        "arn:aws:s3:::*-${var.account_name}",
        "arn:aws:s3:::*-${var.account_name}/*",
      ]
    }
  }

  # Ceiling for modules/github-oidc-roles' ManageAppRds and
  # RdsManagedMasterSecret statements, which hold the exact action lists.
  # rds:* rather than mirroring that list, for the same 6,144-character
  # reason as ManageAppS3Buckets above. kms:DescribeKey is what RDS needs
  # from the caller to use the AWS-managed aws/rds and aws/secretsmanager
  # keys.
  dynamic "statement" {
    for_each = var.enable_rds ? [1] : []
    content {
      sid       = "ManageAppRds"
      effect    = "Allow"
      actions   = ["rds:*", "kms:DescribeKey"]
      resources = ["*"]
    }
  }

  # manage_master_user_password (baked into modules/rds): RDS creates and
  # later deletes the master password secret as the caller, so the caller
  # needs these on it. RDS always names that secret rds!<resource-id>, so
  # this stays scoped to RDS-managed secrets — no app secret is reachable.
  dynamic "statement" {
    for_each = var.enable_rds ? [1] : []
    content {
      sid       = "RdsManagedMasterSecret"
      effect    = "Allow"
      actions   = ["secretsmanager:*"]
      resources = ["arn:aws:secretsmanager:eu-west-2:${data.aws_caller_identity.current.account_id}:secret:rds!*"]
    }
  }

  # Ceiling for modules/github-oidc-roles' ReadDns, CreateDns, ManageDns
  # and ManageCertificates statements, which hold the exact action lists:
  # public hosted zones, their records, and ACM certificates validated
  # through them. route53:*/acm:* for the same 6,144-character reason as
  # ManageAppS3Buckets. route53:* does not include domain registration
  # (that's route53domains:*).
  dynamic "statement" {
    for_each = var.enable_dns ? [1] : []
    content {
      sid       = "ManageDns"
      effect    = "Allow"
      actions   = ["route53:*", "acm:*"]
      resources = ["*"]
    }
  }

  # Roles this account manages by exact, known name — e.g. network's two
  # spoke-wiring roles (modules/tgw-spoke-wiring-role). Unlike the flow-log
  # role above, these have fixed names chosen by whatever calls this
  # module, so they can be scoped to exact ARNs instead of left wide.
  dynamic "statement" {
    for_each = length(var.manage_named_roles) > 0 ? [1] : []
    content {
      sid    = "ManageNamedRoles"
      effect = "Allow"
      actions = [
        "iam:GetRole",
        "iam:CreateRole",
        "iam:DeleteRole",
        "iam:TagRole",
        "iam:UntagRole",
        "iam:AttachRolePolicy",
        "iam:DetachRolePolicy",
        "iam:PutRolePolicy",
        "iam:GetRolePolicy",
        "iam:DeleteRolePolicy",
        "iam:ListRolePolicies",
        "iam:ListAttachedRolePolicies",
        "iam:UpdateRole",
        "iam:UpdateAssumeRolePolicy",
      ]
      resources = [
        for name in var.manage_named_roles :
        "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${name}"
      ]
    }
  }

  # Escape hatch for a genuinely one-off need that doesn't fit any of the
  # toggles above — see extra_policy_json's description below. Empty for
  # every account today; prefer adding a new toggle over reaching for this
  # if a second account ever needs the same thing.
  source_policy_documents = var.extra_policy_json != "" ? [var.extra_policy_json] : []
}

resource "aws_iam_policy" "terraform_deploy_boundary" {
  name = "TerraformDeployPermissionsBoundary"

  # Deliberately NOT account-specific (see var.account_name for that,
  # used in tags below instead) - description is ForceNew on
  # aws_iam_policy (AWS's IAM API has no "update description" operation),
  # so embedding var.account_name here would force a destroy-and-recreate
  # of this exact policy on every account rename. Destroying it requires
  # iam:DeletePolicyVersion, which TerraformDeploy's own boundary
  # deliberately doesn't grant it against itself - see this module's
  # main.tf header. A cosmetic rename should never be able to trip that.
  description = "Caps TerraformDeploy's effective permissions to what this account actually manages. Not editable by TerraformDeploy itself — see this module's main.tf header."
  policy      = data.aws_iam_policy_document.terraform_deploy_boundary.json

  tags = {
    ManagedBy   = "Terraform"
    AccountName = var.account_name
  }
}
