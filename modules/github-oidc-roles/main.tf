# =====================================================================================================================================================================
# This module creates the IAM (Identity and Access Management) identities that GitHub Actions uses to run Terraform.
# It solves two separate problems:

# 1. Secure login (authentication), with no stored secrets.
# It sets up OIDC (OpenID Connect) trust between AWS and GitHub. On every workflow run, GitHub proves who it is with a
# short-lived token, instead of a long-lived AWS access key sitting in a GitHub secret forever (a leaked long-lived key
# would be a standing risk). The trust policy only lets a few things log in: three specific GitHub Environment names
# (production-approval, automated, teardown-approval), plus a break-glass path for a human with MFA (multi-factor
# authentication) in the management account.

# 2. What that identity is allowed to do (authorization).
# Once logged in, the role needs permission to actually create and manage infrastructure: VPCs (Virtual Private Clouds),
# Transit Gateway attachments, IAM roles it needs to hand off to other AWS services, SSM (Systems Manager) parameters,
# its own state file in S3, and so on. That's the permissions policy in this file. It's one shared policy, written wide
# enough to cover whatever any account calling this module might need (a network account needs far more permissions
# than a monitoring account does, but they both call this same module).
#
# It also creates a second, read-only role (TerraformPlan) for pull-request-time plans, so a plan run can never
# accidentally change anything.
# =======================================================================================================================================================================

# Data source block: a read-only lookup that asks AWS "who am I, right now, in this Terraform run?"
# It returns three things about whichever AWS account/credentials Terraform is currently authenticated as:
# account_id — the 12-digit AWS account number
# arn — the full ARN (Amazon Resource Name, AWS's unique identifier string) of the identity being used
# user_id — a unique ID for that identity
data "aws_caller_identity" "read_current_account" {}

# ====================================================================================================================
# Resource block: creates the GitHub OIDC provider. This is what lets AWS trust a token from GitHub Actions, instead
# of needing a stored access key. Every caller (dev, prod, security, etc.) creates and owns its own provider.
# prevent_destroy is set because every account's ability to log in via GitHub Actions depends on this staying in place.
# ====================================================================================================================
resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]

  tags = {
    ManagedBy   = "Terraform"
    Repo        = "${var.github_org}/${var.github_repo}"
    AccountName = var.account_name
  }

  lifecycle {
    prevent_destroy = true
  }
}

# "locals" are just named shortcuts: values computed once here, then reused by name later in the file,
# instead of writing out the full expression every time.
locals {
  # A short alias for the OIDC provider resource's ARN. Used below in the TerraformDeploy and TerraformPlan trust
  # policies (the GitHubActionsCI statement), so we don't have to write out the full resource reference every time.
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn

  # The allow-list of the three GitHub Environments that are trusted to log in as this role.
  trusted_environment_subs = [
    "repo:${var.github_org}/${var.github_repo}:environment:production-approval",
    "repo:${var.github_org}/${var.github_repo}:environment:automated",
    "repo:${var.github_org}/${var.github_repo}:environment:teardown-approval",
  ]
}

# ======================================================================================
# Trust policy for the terraform_deploy role. This answers: "who is allowed to log in as this role at all?"
# ======================================================================================
data "aws_iam_policy_document" "github_actions_trust_policy" {
  # Emergency access: only the break glass IAM user(BreakGlassAdmin) in the management
  # account, and only with MFA. Principal stays as :root (the account),
  # with aws:PrincipalArn narrowing it to one user. This avoids the trust
  # silently breaking if the user is ever deleted and recreated.
  statement {
    sid     = "ManagementAccountBreakGlass"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.management_account_id}:root"]
    }
    condition {
      test     = "Bool"
      variable = "aws:MultiFactorAuthPresent"
      values   = ["true"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:PrincipalArn"
      values   = ["arn:aws:iam::${var.management_account_id}:user/${var.break_glass_user_name}"]
    }
  }

  # GitHub Actions logs in as this role via OIDC.
  statement {
    sid     = "GitHubActionsCI"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = local.trusted_environment_subs
    }
  }
}

# ======================================================================================
# Deploy role permissions
# ======================================================================================
data "aws_iam_policy_document" "permissions" {
  # VPC (Virtual Private Cloud), Site-to-Site VPN, and EC2 instances
  statement {
    sid       = "NetworkAndCompute"
    effect    = "Allow"
    actions   = ["ec2:*"]
    resources = ["*"]
  }

  statement {
    sid    = "ManageInstanceRoles"
    effect = "Allow"
    actions = [
      # Role management
      "iam:CreateRole",
      "iam:GetRole",
      "iam:DeleteRole",
      "iam:TagRole",
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:PutRolePermissionsBoundary",
      "iam:GetRolePolicy",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:UpdateRole",
      "iam:UpdateAssumeRolePolicy",

      # Instance profile management
      "iam:CreateInstanceProfile",
      "iam:DeleteInstanceProfile",
      "iam:GetInstanceProfile",
      "iam:AddRoleToInstanceProfile",
      "iam:RemoveRoleFromInstanceProfile",
      # AWS won't delete a role if something is still attached to it.
      # Terraform checks for that before deleting a role, and this
      # permission is what lets it check. Without it, deleting a role fails
      # even though the delete permission itself is right there.
      "iam:ListInstanceProfilesForRole",

      # OIDC and policy management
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
      "iam:GetPolicy",
      "iam:ListPolicies",
      "iam:CreatePolicy",
      "iam:DeletePolicy",
      "iam:GetPolicyVersion",
      "iam:ListPolicyVersions",
      "iam:CreatePolicyVersion",
      "iam:DeletePolicyVersion",
      # Creating a policy WITH tags needs an extra permission beyond just
      # "create" — the same pattern shows up again below for SSM and
      # CloudWatch Logs. This one covers the flow-log delivery role's policy.
      "iam:TagPolicy",
      "iam:UntagPolicy",
      "iam:ListPolicyTags"
    ]
    resources = ["*"]
  }

  # Kept as its own statement on purpose, not merged into ManageInstanceRoles
  # above. AWS treats "I can manage this role" and "I can hand this role to
  # another AWS service to use" as two separate permissions — being able to
  # create a role doesn't automatically let you give it away. We need this
  # because creating a flow log means telling EC2 "use this role to write
  # logs," which needs its own explicit permission. resources = ["*"] is
  # used because the role's name is generated by Terraform, so there's no
  # fixed ID to lock this down to ahead of time — but the condition below
  # still limits it so the role can only be handed to the flow-logs
  # service, not just any AWS service.
  statement {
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

  # Permissions for the encryption key used on flow logs (see modules/vpc's
  # aws_kms_key.flow_log / aws_kms_alias.flow_log).
  #
  # Deliberately not "kms:*" (every possible KMS action) — only what's
  # needed to create, read, update, and delete this one key. Notably
  # missing: permission to actually USE the key to encrypt or decrypt data
  # (this role only manages the key, it never reads or writes data with
  # it), and permission to hand out access to it (kms:CreateGrant).
  # Granting that broadly is a well-known way a role can quietly gain
  # access to every KMS (Key Management Service) key in the account, not
  # just this one. resources = ["*"] is still needed even so: a brand-new
  # key has no ID yet, so there's nothing to scope the permission to at
  # the moment it's created.
  statement {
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

  statement {
    # Used to be VPN-only, but now also covers the flow-log CloudWatch Logs
    # group — both are really just "a CloudWatch log group this account
    # creates," so the same permissions cover either one.
    sid    = "CloudWatchLogGroups"
    effect = "Allow"
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogGroups",
      "logs:DeleteLogGroup",
      # Creating a log group WITH tags needs its own extra permission —
      # same pattern noted for SSM below.
      "logs:TagResource",
      "logs:UntagResource",
      "logs:ListTagsForResource",
      # Setting the retention period and the encryption key are each their
      # own separate call behind the scenes, not part of creating the log
      # group — so each needs its own permission too.
      "logs:PutRetentionPolicy",
      "logs:DeleteRetentionPolicy",
      "logs:AssociateKmsKey",
      "logs:DisassociateKmsKey"
    ]
    resources = ["*"]
  }

  # SSM (Systems Manager) Parameter Store access, in both the management account and the current account.
  statement {
    sid    = "SSMParameterStore"
    effect = "Allow"
    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:GetParametersByPath",
      "ssm:PutParameter",
      "ssm:DeleteParameter",
      # Every SSM parameter here gets tags. Tagging one is a separate call
      # from creating it, so it needs its own permission. UntagResource
      # covers the opposite case — a tag that gets removed later.
      "ssm:AddTagsToResource",
      "ssm:RemoveTagsFromResource",
      # Terraform reads back a parameter's current tags on every plan and
      # apply, to check they still match the code. This action can be
      # scoped to one specific parameter (unlike DescribeParameters below),
      # so it belongs up here.
      "ssm:ListTagsForResource"
    ]
    resources = [
      # Management account paths
      "arn:aws:ssm:eu-west-2:${var.management_account_id}:parameter/organizations/*",
      "arn:aws:ssm:eu-west-2:${var.management_account_id}:parameter/transit-gateway/*",
      # Current account paths
      "arn:aws:ssm:eu-west-2:${data.aws_caller_identity.read_current_account.account_id}:parameter/organizations/*",
      "arn:aws:ssm:eu-west-2:${data.aws_caller_identity.read_current_account.account_id}:parameter/transit-gateway/*",
      # App runtime config (e.g. a database hostname) that External Secrets
      # Operator syncs into the cluster. Current account only.
      "arn:aws:ssm:eu-west-2:${data.aws_caller_identity.read_current_account.account_id}:parameter/apps/*",
      # Network's edge load balancer details (DNS name, zone ID) that the
      # spoke accounts read to point their DNS at it. Current account only;
      # only network's boundary allows this path.
      "arn:aws:ssm:eu-west-2:${data.aws_caller_identity.read_current_account.account_id}:parameter/edge/*"
    ]
  }

  # This action can't be scoped to specific parameters at all — it's a
  # search/filter API over the whole parameter store, so AWS always checks
  # it against the whole account, never one parameter. Scoping it inside
  # SSMParameterStore above would look correct but silently grant nothing,
  # so it needs its own wide-open statement instead.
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

  dynamic "statement" {
    for_each = length(var.extra_assumable_role_arns) > 0 ? [1] : []
    content {
      sid       = "AssumeExtraRoles"
      effect    = "Allow"
      actions   = ["sts:AssumeRole"]
      resources = var.extra_assumable_role_arns
    }
  }

  # Access to this account's own Terraform state file in S3 — locked to
  # just this account's own folder, not the whole bucket. Every account has
  # this same statement, each locked to its own folder, so one account's
  # pipeline can never read or touch another account's state.
  # state_key_prefix must match the key used in this account's own backend
  # configuration.
  statement {
    sid    = "StateFileAccess"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject", # the lock file that Terraform's state locking (use_lockfile) writes and deletes
    ]
    resources = [
      "arn:aws:s3:::${var.state_bucket_name}/${var.state_key_prefix}/*"
    ]
  }

  # ListBucket works differently from GetObject/PutObject — it always
  # targets the whole bucket, never one file's path, so it can't be locked
  # to a folder the same way the statement above is. The s3:prefix
  # condition below is the only way to limit what a ListBucket call can see.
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

  statement {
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
      # Same "tag on create" situation as elsewhere: AWS checks this
      # permission before the resource share even has an ID yet, so it
      # can't be scoped to a specific ARN — it has to stay wide open.
      "ram:TagResource",
      "ram:UntagResource",
      "ram:ListTagsForResource"
    ]
    resources = ["*"]
  }

  # modules/eks's cluster, node groups, add-ons, access entries, and Pod
  # Identity associations. eks:* is used the same way ec2:* is above
  # (NetworkAndCompute) — the service exposes too many fine-grained actions
  # to enumerate individually. Which accounts can actually use this is
  # narrowed by their own permissions boundary
  # (modules/terraform-deploy-boundary's enable_eks), the same way
  # NetworkAndCompute is narrowed there by enable_vpc_networking.
  statement {
    sid       = "EksManagement"
    effect    = "Allow"
    actions   = ["eks:*"]
    resources = ["*"]
  }

  # Karpenter's spot-interruption handling (modules/eks's module.karpenter,
  # gated there by var.enable_karpenter) — its own SQS queue plus the
  # EventBridge rules/targets that feed EC2 spot-interruption, rebalance,
  # and instance-state-change notifications into it. Unlike eks:*/ec2:*
  # above, SQS and EventBridge expose few enough actions to enumerate
  # individually rather than wildcard the whole service.
  #
  # resources = ["*"] for the same reason as EksManagement/PassEksRoles:
  # the queue and rule names are derived from the cluster name
  # (Karpenter-<cluster_name>) inside the community module, and this
  # shared policy has no cluster-name input to scope an exact ARN against.
  statement {
    sid    = "KarpenterInterruptionQueue"
    effect = "Allow"
    actions = [
      "sqs:CreateQueue",
      "sqs:DeleteQueue",
      "sqs:GetQueueAttributes",
      "sqs:SetQueueAttributes",
      "sqs:TagQueue",
      "sqs:UntagQueue",
      "sqs:ListQueueTags",
      "events:PutRule",
      "events:DescribeRule",
      "events:DeleteRule",
      "events:EnableRule",
      "events:DisableRule",
      "events:PutTargets",
      "events:RemoveTargets",
      "events:ListTargetsByRule",
      "events:TagResource",
      "events:UntagResource",
      "events:ListTagsForResource",
    ]
    resources = ["*"]
  }

  # Handing the cluster role, node role, and Pod Identity role to the EKS
  # service — a separate permission from being able to create those roles
  # (see PassFlowLogDeliveryRole above for why AWS treats these as two
  # different grants).
  statement {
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

  # CreateAccessEntry for an EC2_LINUX entry (Karpenter's node role, via the
  # community karpenter submodule's aws_eks_access_entry.node) also checks
  # iam:PassRole on that role, but doesn't satisfy PassEksRoles' iam:PassedToService
  # condition above — so it gets its own unconditioned grant, scoped by name
  # to this account's Karpenter-* roles instead.
  statement {
    sid       = "PassKarpenterNodeRoleForAccessEntry"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${data.aws_caller_identity.read_current_account.account_id}:role/Karpenter-*"]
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
  # spot.amazonaws.com: AWSServiceRoleForEC2Spot, which EC2 requires before
  # any Spot instance can launch in the account (Karpenter's NodePool
  # prefers Spot). Created by aws_iam_service_linked_role.spot in
  # member-accounts/development/main.tf. Like the rest of this policy it's
  # granted in every account; the boundary only allows it where enable_eks
  # is true.
  #
  # rds.amazonaws.com: AWSServiceRoleForRDS, created the first time
  # modules/rds launches an instance in the account. The boundary only
  # allows it where enable_rds is true.
  #
  # elasticloadbalancing.amazonaws.com: AWSServiceRoleForElasticLoadBalancing,
  # created the first time a load balancer is launched in the account
  # (network's edge ALB). Only network's boundary allows it.
  statement {
    sid       = "EksServiceLinkedRoles"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["eks.amazonaws.com", "eks-nodegroup.amazonaws.com", "spot.amazonaws.com", "rds.amazonaws.com", "elasticloadbalancing.amazonaws.com"]
    }
  }

  # EKS's CreateCluster call needs to grant itself use of the caller-owned
  # KMS key behind encryption_config (Kubernetes Secrets envelope
  # encryption) — that's a KMS grant, a separate mechanism from the key
  # policy already set on that key. AWS's own docs are explicit that
  # kms:GrantIsForAWSResource cannot be used to scope this for
  # CreateCluster, so this has to stay unscoped by resource, the same as
  # the other dynamically-named-key KMS statements in this file.
  statement {
    sid    = "EksKmsGrant"
    effect = "Allow"
    actions = [
      "kms:CreateGrant",
      "kms:ListGrants",
      "kms:RevokeGrant",
    ]
    resources = ["*"]
  }

  # modules/ecr's KMS-encrypted repositories (repository_encryption_type
  # = "KMS", no explicit key, so this is always the AWS-managed aws/ecr
  # key). resources = ["*"] for the same reason as EksKmsGrant above — an
  # AWS-managed key's ID isn't known ahead of time to scope to.
  # DescribeKey/CreateGrant let a repository actually use the key;
  # RetireGrant is specifically what deleting a repository needs (see
  # modules/ecr's own header and AWS's ECR encryption-at-rest docs).
  statement {
    sid    = "EcrKmsKey"
    effect = "Allow"
    actions = [
      "kms:DescribeKey",
      "kms:CreateGrant",
      "kms:RetireGrant",
    ]
    resources = ["*"]
  }

  # modules/ecr itself — creating/managing the repository, its lifecycle
  # policy, and its (cross-account) repository policy. Scoped to every
  # repository in this account rather than a named list (unlike
  # ManageInstanceRoles' fixed role names) because an account that calls
  # modules/ecr is specifically a shared-registry account — every
  # repository in it is fair game, there's no "someone else's repo" to
  # protect it from here.
  statement {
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
    resources = ["arn:aws:ecr:eu-west-2:${data.aws_caller_identity.read_current_account.account_id}:repository/*"]
  }

  # modules/s3 (an app's own private bucket, e.g. event-network-hub's) —
  # the bucket itself plus the versioning, encryption, lifecycle, and
  # public access block sub-resources the upstream s3-bucket module
  # creates, and the Get* reads the provider makes on every refresh.
  # GetBucket*/PutBucket* wildcards rather than ~25 individual Get/Put
  # actions, one per bucket sub-resource the provider reads. Scoped by name
  # to buckets ending in -<account_name> (e.g.
  # event-network-hub-development), which is this platform's naming
  # convention for app buckets and keeps the state bucket out of reach.
  # TagResource/UntagResource/ListTagsForResource cover newer AWS provider
  # versions that tag buckets through the S3 Control tagging API instead
  # of Put/GetBucketTagging.
  statement {
    sid    = "ManageAppS3Buckets"
    effect = "Allow"
    actions = [
      "s3:CreateBucket",
      "s3:DeleteBucket",
      "s3:ListBucket",
      "s3:ListBucketVersions",
      "s3:GetBucket*",
      "s3:PutBucket*",
      "s3:DeleteBucketPolicy",
      "s3:GetLifecycleConfiguration",
      "s3:PutLifecycleConfiguration",
      "s3:GetEncryptionConfiguration",
      "s3:PutEncryptionConfiguration",
      "s3:GetAccelerateConfiguration",
      "s3:GetReplicationConfiguration",
      "s3:TagResource",
      "s3:UntagResource",
      "s3:ListTagsForResource",
    ]
    resources = ["arn:aws:s3:::*-${var.account_name}"]
  }

  # modules/rds (an app's own PostgreSQL instance, e.g. event-network-hub's):
  # the instance and its DB subnet group, plus the tags the upstream
  # module sets. Describe*/ListTagsForResource are what the provider reads
  # on every refresh; some Describe calls (engine versions, orderable
  # instance options) have no resource-level scoping, hence "*" for reads.
  # Writes are scoped to this account's own RDS resources. The security
  # group modules/rds creates is covered by NetworkAndCompute (ec2:*).
  # The boundary only allows any of this where enable_rds is true.
  statement {
    sid    = "ReadAppRds"
    effect = "Allow"
    actions = [
      "rds:Describe*",
      "rds:ListTagsForResource",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "ManageAppRds"
    effect = "Allow"
    actions = [
      "rds:CreateDBInstance",
      "rds:ModifyDBInstance",
      "rds:DeleteDBInstance",
      "rds:RebootDBInstance",
      "rds:DeleteDBInstanceAutomatedBackup",
      "rds:CreateDBSubnetGroup",
      "rds:ModifyDBSubnetGroup",
      "rds:DeleteDBSubnetGroup",
      "rds:AddTagsToResource",
      "rds:RemoveTagsFromResource",
    ]
    resources = ["arn:aws:rds:eu-west-2:${data.aws_caller_identity.read_current_account.account_id}:*"]
  }

  # modules/rds sets manage_master_user_password = true: RDS creates the
  # master password secret (and deletes it with the instance) on the
  # caller's behalf, which per AWS's "Password management with Amazon RDS
  # and AWS Secrets Manager" docs needs secretsmanager:CreateSecret and
  # TagResource on the caller. RDS always names it rds!<resource-id>, so
  # this is scoped to RDS-managed secrets only. kms:DescribeKey (on the
  # AWS-managed aws/secretsmanager key) is already granted by EcrKmsKey.
  statement {
    sid    = "RdsManagedMasterSecret"
    effect = "Allow"
    actions = [
      "secretsmanager:CreateSecret",
      "secretsmanager:TagResource",
      "secretsmanager:DeleteSecret",
      "secretsmanager:DescribeSecret",
      # modules/rds' explicit 7-day rotation schedule
      # (aws_secretsmanager_secret_rotation in the upstream module):
      # RotateSecret sets it, CancelRotateSecret removes it on destroy.
      "secretsmanager:RotateSecret",
      "secretsmanager:CancelRotateSecret",
    ]
    resources = ["arn:aws:secretsmanager:eu-west-2:${data.aws_caller_identity.read_current_account.account_id}:secret:rds!*"]
  }

  # Public DNS: a hosted zone, its records, and ACM certificates validated
  # through DNS — development's preview.<domain> zone + wildcard
  # certificate, and production's delegation record for it. Domain
  # registration (route53domains:*) is deliberately absent: the domain
  # itself is bought and renewed by hand.
  # The boundary only allows any of this where enable_dns is true.
  #
  # Reads use Get*/List*/Describe* (like ReadAppRds' rds:Describe*): the
  # provider's refresh calls change between versions, and read-only
  # wildcards can't modify anything. "*" because ListHostedZones*,
  # GetChange and ACM's List* have no resource-level scoping.
  statement {
    sid    = "ReadDns"
    effect = "Allow"
    actions = [
      "route53:Get*",
      "route53:List*",
      "acm:Describe*",
      "acm:List*",
    ]
    resources = ["*"]
  }

  # CreateHostedZone and RequestCertificate are the only two that can't be
  # scoped to a resource (the zone/certificate doesn't exist yet).
  statement {
    sid    = "CreateDns"
    effect = "Allow"
    actions = [
      "route53:CreateHostedZone",
      "acm:RequestCertificate",
    ]
    resources = ["*"]
  }

  # Everything after creation is scoped: hosted zones (global, so no
  # region/account in the ARN — Route53 zone ARNs never carry one) and this
  # account's own eu-west-2 certificates.
  statement {
    sid    = "ManageDns"
    effect = "Allow"
    actions = [
      "route53:DeleteHostedZone",
      "route53:UpdateHostedZoneComment",
      "route53:ChangeResourceRecordSets",
      "route53:ChangeTagsForResource",
    ]
    resources = ["arn:aws:route53:::hostedzone/*"]
  }

  statement {
    sid    = "ManageCertificates"
    effect = "Allow"
    actions = [
      "acm:DeleteCertificate",
      "acm:AddTagsToCertificate",
      "acm:RemoveTagsFromCertificate",
    ]
    resources = ["arn:aws:acm:eu-west-2:${data.aws_caller_identity.read_current_account.account_id}:certificate/*"]
  }

  # Central ingress (docs/central-ingress-design.md): the internet-facing
  # edge ALB in the network account, its listeners, rules and target
  # groups, and the WAF web ACL in front of it. Granted to every account
  # like the rest of this policy; only network's boundary allows any of it.
  #
  # Reads are wildcards for the same reason as ReadDns. "*" because
  # elasticloadbalancing:Describe* and wafv2:List* have no resource-level
  # scoping.
  statement {
    sid    = "ReadLoadBalancingAndWaf"
    effect = "Allow"
    actions = [
      "elasticloadbalancing:Describe*",
      "wafv2:Get*",
      "wafv2:List*",
      "wafv2:Describe*",
      "wafv2:CheckCapacity",
    ]
    resources = ["*"]
  }

  # Load balancers, listeners, rules and target groups all live under this
  # account's eu-west-2 elasticloadbalancing ARNs, creation included. No
  # Register/DeregisterTargets: targets are registered by the Load Balancer
  # Controller in each spoke through its own cross-account role, never by
  # Terraform. SetWebAcl is what wafv2:AssociateWebACL needs on the ALB.
  statement {
    sid    = "ManageLoadBalancing"
    effect = "Allow"
    actions = [
      "elasticloadbalancing:CreateLoadBalancer",
      "elasticloadbalancing:DeleteLoadBalancer",
      "elasticloadbalancing:ModifyLoadBalancerAttributes",
      "elasticloadbalancing:SetSecurityGroups",
      "elasticloadbalancing:SetSubnets",
      "elasticloadbalancing:SetIpAddressType",
      "elasticloadbalancing:CreateTargetGroup",
      "elasticloadbalancing:DeleteTargetGroup",
      "elasticloadbalancing:ModifyTargetGroup",
      "elasticloadbalancing:ModifyTargetGroupAttributes",
      "elasticloadbalancing:CreateListener",
      "elasticloadbalancing:DeleteListener",
      "elasticloadbalancing:ModifyListener",
      "elasticloadbalancing:ModifyListenerAttributes",
      "elasticloadbalancing:AddListenerCertificates",
      "elasticloadbalancing:RemoveListenerCertificates",
      "elasticloadbalancing:CreateRule",
      "elasticloadbalancing:DeleteRule",
      "elasticloadbalancing:ModifyRule",
      "elasticloadbalancing:SetRulePriorities",
      "elasticloadbalancing:AddTags",
      "elasticloadbalancing:RemoveTags",
      "elasticloadbalancing:SetWebAcl",
    ]
    resources = ["arn:aws:elasticloadbalancing:eu-west-2:${data.aws_caller_identity.read_current_account.account_id}:*"]
  }

  # A web ACL that uses AWS managed rule groups is also authorised against
  # those rule groups, which live under AWS's own ARNs rather than this
  # account's, so this is scoped to the region instead.
  statement {
    sid    = "ManageWaf"
    effect = "Allow"
    actions = [
      "wafv2:CreateWebACL",
      "wafv2:UpdateWebACL",
      "wafv2:DeleteWebACL",
      "wafv2:AssociateWebACL",
      "wafv2:DisassociateWebACL",
      "wafv2:TagResource",
      "wafv2:UntagResource",
    ]
    resources = ["arn:aws:wafv2:eu-west-2:*"]
  }

  # force_destroy = true (modules/s3's dev setting) means destroying the
  # bucket first deletes every object and object version left in it.
  statement {
    sid       = "EmptyAppS3BucketsOnDestroy"
    effect    = "Allow"
    actions   = ["s3:DeleteObject", "s3:DeleteObjectVersion"]
    resources = ["arn:aws:s3:::*-${var.account_name}/*"]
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
  statement {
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

  # member-accounts/development/main.tf looks up the SSO "administrators"
  # permission set's IAM role by name_regex (data.aws_iam_roles.sso_admin)
  # to grant it a cluster-admin access entry, since IAM Identity Center
  # generates that role's ARN with a suffix this repo doesn't control.
  # iam:ListRoles is a List-type action — AWS's own Service Authorization
  # Reference confirms it has no resource-level permissions at all, so
  # this can't be scoped narrower than "*".
  statement {
    sid       = "EksSsoRoleLookup"
    effect    = "Allow"
    actions   = ["iam:ListRoles"]
    resources = ["*"]
  }

  # The upstream EKS module looks up the latest recommended AMI for a
  # managed node group via a public, AWS-owned SSM parameter (no account
  # ID in the ARN — this isn't one of our own parameters, and our other
  # SSM grants above are scoped to our own account/the management
  # account's /organizations and /transit-gateway paths, which don't
  # cover this at all). Scoped to this account's one region and the
  # /aws/service/eks/ path specifically, not every AWS public parameter.
  statement {
    sid       = "EksOptimizedAmiLookup"
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = ["arn:aws:ssm:eu-west-2::parameter/aws/service/eks/*"]
  }

}
#
# Resource block: creates the TerraformDeploy role, the identity GitHub Actions uses to run Terraform.
resource "aws_iam_role" "terraform_deploy" {
  name                 = var.role_name
  assume_role_policy   = data.aws_iam_policy_document.github_actions_trust_policy.json
  max_session_duration = 3600
  # Defaults to null, meaning no boundary — nothing changes for a caller
  # that doesn't set this. Re-added 2026-08-25: this was removed the same
  # day terraform-org stopped calling this module (its only caller at the
  # time), but every account in this repo is now adopting a permissions
  # boundary of its own via modules/terraform-deploy-boundary, so it's
  # needed here again.
  permissions_boundary = var.permissions_boundary_arn

  tags = {
    ManagedBy   = "Terraform"
    Repo        = "${var.github_org}/${var.github_repo}"
    AccountName = var.account_name
  }

  lifecycle {
    prevent_destroy = true

    # This resource never sets its own inline_policy block — the actual
    # permissions are managed entirely by the separate
    # aws_iam_role_policy.terraform_deploy_policy resource below. But the
    # AWS provider still reads back whatever inline policy is attached to
    # the role for drift detection, so every time that other resource's
    # content changes, this shows up here too as a spurious "changed
    # outside of Terraform" replace on the next plan — nothing outside
    # Terraform actually touched anything.
    ignore_changes = [inline_policy]
  }

}

resource "aws_iam_role_policy" "terraform_deploy_policy" {
  name   = "TerraformDeployPermissions"
  role   = aws_iam_role.terraform_deploy.id
  policy = data.aws_iam_policy_document.permissions.json
}

# ======================================================================================
# Trust policy for the terraform_plan role. This answers: "who is allowed to log in as this role at all?"
# This role is used for pull-request-time plans, so it can read resources but not modify them.
# ======================================================================================
data "aws_iam_policy_document" "github_oidc_trust_plan" {
  # Emergency access: only the break glass IAM user(BreakGlassAdmin) in the management
  # account, and only with MFA. Principal stays as :root (the account),
  # with aws:PrincipalArn narrowing it to one user. This avoids the trust
  # silently breaking if the user is ever deleted and recreated.
  statement {
    sid     = "ManagementAccountBreakGlass"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.management_account_id}:root"]
    }
    condition {
      test     = "Bool"
      variable = "aws:MultiFactorAuthPresent"
      values   = ["true"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:PrincipalArn"
      values   = ["arn:aws:iam::${var.management_account_id}:user/${var.break_glass_user_name}"]
    }
  }

  statement {
    sid     = "GitHubActionsPlan"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        "repo:${var.github_org}/${var.github_repo}:pull_request",
        "repo:${var.github_org}/${var.github_repo}:ref:refs/heads/main",
      ]
    }
  }
}

# Read-only role for the Terraform plan workflow: can read resources, but not modify them.
resource "aws_iam_role" "terraform_plan" {
  name                 = "TerraformPlan"
  assume_role_policy   = data.aws_iam_policy_document.github_oidc_trust_plan.json
  max_session_duration = 3600

  tags = {
    ManagedBy   = "github-actions"
    Repo        = "${var.github_org}/${var.github_repo}"
    AccountName = var.account_name
  }

  lifecycle {
    prevent_destroy = true
  }
}

# Lets terraform_plan borrow the SSMReadOnly role in the management
# account, just to read SSM parameters from there while planning.
resource "aws_iam_role_policy" "terraform_plan_assume_ssm_readonly" {
  name = "AssumeManagementSSMReadOnly"
  role = aws_iam_role.terraform_plan.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "sts:AssumeRole"
      Resource = "arn:aws:iam::${var.management_account_id}:role/SSMReadOnly"
    }]
  })
}

# Grants the read-only TerraformPlan role permission to assume a role in
# another account — whatever is listed in extra_assumable_role_arns — but
# only for accounts that actually pass something in that list. For example,
# the production account passes:
#   extra_assumable_role_arns = [
#     "arn:aws:iam::${nonsensitive(data.aws_ssm_parameter.network_account_id.value)}:role/TgwSpokeWiringProduction",
#   ]
resource "aws_iam_role_policy" "terraform_plan_assume_extra_roles" {
  count = length(var.extra_assumable_role_arns) > 0 ? 1 : 0

  name = "AssumeExtraRoles"
  role = aws_iam_role.terraform_plan.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "sts:AssumeRole"
      Resource = var.extra_assumable_role_arns
    }]
  })
}
# Attaches the AWS-managed ReadOnlyAccess policy to the terraform_plan role, so it can read resources but not modify them.
resource "aws_iam_role_policy_attachment" "terraform_plan_readonly" {
  role       = aws_iam_role.terraform_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# Same idea as TerraformDeploy's StateFileAccess above, but for the
# read-only plan role, locked to this account's own folder.
#
# The ReadOnlyAccess policy attached below already grants read access to
# every bucket in the account, so the read actions here overlap with that.
# What actually matters is write access for state locking
# (PutObject/DeleteObject) — ReadOnlyAccess doesn't grant that, and a
# plan triggered by a pull request should never be able to write outside
# its own folder.

# This policy is scoped to just this account's own folder, so one account's
# plan role can never write to another account's state.
resource "aws_iam_policy" "terraform_plan_s3_role" {
  name = "TerraformPlanS3Policy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "StateFileAccess"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",    # required for S3 state locking (the lock file)
          "s3:DeleteObject", # required to clean up lock files
        ]
        Resource = ["arn:aws:s3:::${var.state_bucket_name}/${var.state_key_prefix}/*"]
      },
      {
        # Targets the whole bucket, not one file's path (see
        # ListOwnPrefixOnly above) — listed mainly to mirror Deploy's
        # setup; ReadOnlyAccess already covers this in practice.
        Sid      = "ListOwnPrefixOnly"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = ["arn:aws:s3:::${var.state_bucket_name}"]
        Condition = {
          StringLike = {
            "s3:prefix" = ["${var.state_key_prefix}/*"]
          }
        }
      }
    ]
  })
}

# Attaches the S3 policy to the terraform_plan role, so it can read and write its own state folder.
resource "aws_iam_role_policy_attachment" "terraform_plan_s3_policy_attachment" {
  role       = aws_iam_role.terraform_plan.name
  policy_arn = aws_iam_policy.terraform_plan_s3_role.arn
}

output "role_arn" {
  value = aws_iam_role.terraform_deploy.arn
}

output "role_name" {
  value = aws_iam_role.terraform_deploy.name
}

output "plan_role_arn" {
  value = aws_iam_role.terraform_plan.arn
}
